import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple's built-in on-device model (iOS 26+, Apple Intelligence devices).
/// Small; best for short tasks such as commit messages and explanations.
struct FoundationModelsProvider: LLMProvider {
    let id = "apple-foundation"
    let displayName = "Apple Intelligence (built-in)"

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    func stream(_ messages: [ChatMessage], options: GenerationOptions) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let text = try await Self.respond(messages, options: options)
                    continuation.yield(text)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func respond(_ messages: [ChatMessage], options: GenerationOptions) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard isAvailable else { throw LLMError.notAvailable("Apple Intelligence is not available on this device.") }
            let instructions = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
            let transcript = messages.filter { $0.role != .system }.map { m in
                m.role == .user ? m.content : "Assistant (earlier reply):\n\(m.content)"
            }.joined(separator: "\n\n")
            let session = LanguageModelSession(instructions: instructions)
            let response = try await session.respond(
                to: transcript,
                options: FoundationModels.GenerationOptions(temperature: Double(options.temperature),
                                                            maximumResponseTokens: options.maxTokens))
            return response.content
        }
        #endif
        throw LLMError.notAvailable("Apple Intelligence needs iOS 26 or later.")
    }
}
