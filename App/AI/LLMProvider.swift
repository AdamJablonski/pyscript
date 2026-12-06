import Foundation

struct GenerationOptions: Sendable {
    var maxTokens = 1_500
    var temperature: Float = 0.2
    /// Generation stops before any of these (cloud models; the tool loop also stops by itself).
    var stop: [String] = []
}

/// A language model backend. Implementations stream text chunks.
protocol LLMProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    func stream(_ messages: [ChatMessage], options: GenerationOptions) -> AsyncThrowingStream<String, Error>
}

enum LLMError: LocalizedError {
    case notAvailable(String)
    case http(Int, String)
    case missingKey

    var errorDescription: String? {
        switch self {
        case .notAvailable(let why): return why
        case .http(let code, let body): return "The server returned \(code): \(body.prefix(300))"
        case .missingKey: return "Add an API key in Settings → AI first."
        }
    }
}

/// Deterministic provider for the simulator, tests and UI previews.
struct MockProvider: LLMProvider {
    let id = "mock"
    let displayName = "Mock model (testing)"
    var reply: String?

    func stream(_ messages: [ChatMessage], options: GenerationOptions) -> AsyncThrowingStream<String, Error> {
        let request = messages.last?.content ?? ""
        let text = reply ?? """
        This is the mock model. On a real device, download a model in Settings → AI.

        You asked: \(request.components(separatedBy: "Request: ").last ?? request)
        """
        return AsyncThrowingStream { continuation in
            let task = Task {
                for word in text.split(separator: " ", omittingEmptySubsequences: false) {
                    try? await Task.sleep(for: .milliseconds(8))
                    if Task.isCancelled { break }
                    continuation.yield(String(word) + " ")
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
