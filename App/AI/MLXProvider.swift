import Foundation
#if canImport(MLXLLM)
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers
#endif

/// Local model running with MLX on the device's GPU. Weights come from `ModelManager`.
struct MLXProvider: LLMProvider {
    let model: ModelCatalog.Entry
    let directory: URL

    var id: String { "mlx:\(model.repo)" }
    var displayName: String { model.name }

    static var isSupported: Bool {
        #if canImport(MLXLLM) && !targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// Unloads the model (memory warning or app in the background; iOS does not allow GPU work there).
    static func releaseMemory() {
        #if canImport(MLXLLM) && !targetEnvironment(simulator)
        Task { await MLXEngine.shared.unload() }
        #endif
    }

    func stream(_ messages: [ChatMessage], options: GenerationOptions) -> AsyncThrowingStream<String, Error> {
        #if canImport(MLXLLM) && !targetEnvironment(simulator)
        return MLXEngine.shared.stream(directory: directory, messages: messages, options: options)
        #else
        return AsyncThrowingStream { $0.finish(throwing: LLMError.notAvailable(
            "Local models run on a real iPhone or iPad (the simulator has no GPU support for MLX).")) }
        #endif
    }
}

#if canImport(MLXLLM) && !targetEnvironment(simulator)
/// Keeps one model loaded at a time.
actor MLXEngine {
    static let shared = MLXEngine()

    private var loadedDirectory: URL?
    private var container: ModelContainer?

    nonisolated func stream(directory: URL, messages: [ChatMessage],
                            options: GenerationOptions) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.generate(directory: directory, messages: messages, options: options) { chunk in
                        continuation.yield(chunk)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private var isGenerating = false

    /// Frees the model (memory warning, app in background, or a different model chosen).
    func unload() {
        guard !isGenerating else {
            Memory.clearCache()
            return
        }
        container = nil
        loadedDirectory = nil
        Memory.clearCache()
    }

    private func load(_ directory: URL) async throws -> ModelContainer {
        if let container, loadedDirectory == directory { return container }
        container = nil
        Memory.clearCache()
        Memory.cacheLimit = DeviceProfile.current.gpuCacheLimitBytes
        // If iOS ends the app while loading, the next launch can tell the user why.
        UserDefaults.standard.set(directory.lastPathComponent.replacingOccurrences(of: "--", with: "/"),
                                  forKey: ModelManager.loadingMarkerKey)
        defer { UserDefaults.standard.removeObject(forKey: ModelManager.loadingMarkerKey) }
        let loaded = try await LLMModelFactory.shared.loadContainer(from: directory, using: TransformersTokenizerLoader())
        container = loaded
        loadedDirectory = directory
        return loaded
    }

    private func generate(directory: URL, messages: [ChatMessage], options: GenerationOptions,
                          onChunk: @Sendable (String) -> Void) async throws {
        let model = try await load(directory)
        isGenerating = true
        defer {
            isGenerating = false
            Memory.clearCache()
        }
        let system = messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
        let history: [Chat.Message] = messages.filter { $0.role != .system }.map {
            $0.role == .user ? .user($0.content) : .assistant($0.content)
        }
        let session = ChatSession(
            model,
            instructions: system.isEmpty ? nil : system,
            generateParameters: GenerateParameters(maxTokens: options.maxTokens,
                                                   maxKVSize: DeviceProfile.current.maxKVSize,
                                                   temperature: options.temperature,
                                                   topP: 0.95),
            // Qwen3 and similar: answer directly instead of emitting long <think> blocks.
            additionalContext: ["enable_thinking": false])
        for try await chunk in session.streamResponse(to: history) {
            try Task.checkCancellation()
            onChunk(chunk)
        }
    }
}

/// Adapts swift-transformers' tokenizer to MLXLMCommon's protocol.
struct TransformersTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let upstream = try await Tokenizers.AutoTokenizer.from(modelFolder: directory)
        return TokenizerBridge(upstream: upstream)
    }
}

struct TokenizerBridge: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
#endif
