import Foundation

/// Optional cloud model with the user's own key. Off by default; the key lives in the Keychain.
struct RemoteProvider: LLMProvider {
    enum Kind: String, CaseIterable, Codable, Sendable {
        case openAICompatible = "OpenAI-compatible"
        case anthropic = "Anthropic"
    }

    var kind: Kind
    var baseURL: URL
    var model: String
    var apiKey: String

    var id: String { "remote:\(kind.rawValue):\(model)" }
    var displayName: String { "\(model) (\(baseURL.host ?? "remote"))" }

    func stream(_ messages: [ChatMessage], options: GenerationOptions) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeRequest(messages, options: options)
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        var body = ""
                        for try await line in bytes.lines { body += line; if body.count > 2_000 { break } }
                        throw LLMError.http(http.statusCode, body)
                    }
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        if let chunk = Self.parseChunk(payload, kind: kind), !chunk.isEmpty {
                            continuation.yield(chunk)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func makeRequest(_ messages: [ChatMessage], options: GenerationOptions) throws -> URLRequest {
        guard !apiKey.isEmpty else { throw LLMError.missingKey }
        var request: URLRequest
        var body: [String: Any]
        switch kind {
        case .openAICompatible:
            request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            body = [
                "model": model,
                "stream": true,
                "max_tokens": options.maxTokens,
                "temperature": options.temperature,
                "messages": messages.map { ["role": $0.role.rawValue, "content": $0.content] },
            ]
            if !options.stop.isEmpty { body["stop"] = Array(options.stop.prefix(4)) }
        case .anthropic:
            request = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let system = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
            body = [
                "model": model,
                "stream": true,
                "max_tokens": options.maxTokens,
                "temperature": options.temperature,
                "system": system,
                "messages": messages.filter { $0.role != .system }.map { ["role": $0.role.rawValue, "content": $0.content] },
            ]
            if !options.stop.isEmpty { body["stop_sequences"] = options.stop }
        }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 120
        return request
    }

    static func parseChunk(_ payload: String, kind: Kind) -> String? {
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        switch kind {
        case .openAICompatible:
            let choices = json["choices"] as? [[String: Any]]
            let delta = choices?.first?["delta"] as? [String: Any]
            return delta?["content"] as? String
        case .anthropic:
            guard json["type"] as? String == "content_block_delta",
                  let delta = json["delta"] as? [String: Any] else { return nil }
            return delta["text"] as? String
        }
    }
}
