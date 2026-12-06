import Foundation

/// Chat + edit loop for one project.
@MainActor
final class AssistantViewModel: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var streamingText = ""
    @Published private(set) var isGenerating = false
    @Published var pendingPlan: EditPlan?
    @Published private(set) var canUndo = false
    @Published var errorMessage: String?

    var contextBuilder = ContextBuilder.forCurrentDevice
    var providerFactory: @MainActor () -> any LLMProvider = { ModelManager.shared.currentProvider() }
    /// Whether this request may use tools (read, search, edit, run); see `AgentMode`.
    var usesTools: @MainActor () -> Bool = { AgentMode.current.usesTools(for: ModelManager.shared.choice) }
    /// Runs code for the tools (replaced in tests).
    var codeRunner: @MainActor () -> any AgentCodeRunning = { HeadlessCodeRunner() }
    /// The loop's settings; on-device models get a smaller budget.
    var agentLoop: @MainActor () -> AgentLoop = {
        var loop = AgentLoop()
        if case .remote = ModelManager.shared.choice { return loop }
        let profile = DeviceProfile.current
        loop.budgetChars = profile.contextBudgetChars
        loop.maxSteps = 6
        loop.options.maxTokens = 1_500
        return loop
    }

    private var generation: Task<Void, Never>?
    private var undoStack: [[(path: String, before: String?)]] = []

    func send(_ request: String, workspace: ProjectWorkspace, errors: [ConsoleEntry]) {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating else { return }
        workspace.save()

        if usesTools() {
            sendWithTools(trimmed, workspace: workspace, errors: errors)
            return
        }
        let prompt = contextBuilder.messages(
            request: trimmed, history: messages, files: workspace.files, openFile: workspace.openFile,
            read: { try? workspace.read($0) }, errors: errors)
        messages.append(ChatMessage(role: .user, content: trimmed))
        streamingText = ""
        isGenerating = true
        errorMessage = nil
        let provider = providerFactory()

        generation = Task { [weak self] in
            var reply = ""
            do {
                for try await chunk in provider.stream(prompt, options: GenerationOptions()) {
                    reply += chunk
                    self?.streamingText = Self.stripThinking(reply)
                }
            } catch is CancellationError {
            } catch {
                self?.errorMessage = error.localizedDescription
            }
            self?.finish(reply: Self.stripThinking(reply), workspace: workspace)
        }
    }

    /// The tool loop: the model reads, searches, edits (staged) and runs; staged edits become
    /// the review at the end.
    private func sendWithTools(_ request: String, workspace: ProjectWorkspace, errors: [ConsoleEntry]) {
        let prompt = contextBuilder.agentMessages(
            request: request, history: messages, files: workspace.files, openFile: workspace.openFile,
            read: { try? workspace.read($0) }, errors: errors)
        messages.append(ChatMessage(role: .user, content: request))
        streamingText = ""
        isGenerating = true
        errorMessage = nil
        let provider = providerFactory()
        let loop = agentLoop()
        let toolbox = AgentToolbox(workspace: workspace, maxOutputChars: contextBuilder.maxFileChars)
        toolbox.runner = codeRunner()

        generation = Task { [weak self] in
            var text = ""
            do {
                let outcome = try await loop.run(provider: provider, messages: prompt, toolbox: toolbox,
                    onActivity: { result in
                        self?.streamingText = ""
                        self?.messages.append(ChatMessage(role: .assistant, content: result.summary,
                                                          kind: .activity(isError: result.isError)))
                    },
                    onText: { self?.streamingText = $0 })
                text = outcome.text
                if outcome.stoppedAtLimit {
                    text += (text.isEmpty ? "" : "\n\n") + "(Stopped after \(outcome.steps) tool rounds.)"
                }
            } catch is CancellationError {
            } catch {
                self?.errorMessage = error.localizedDescription
            }
            self?.finishTools(reply: text, toolbox: toolbox, workspace: workspace)
        }
    }

    private func finishTools(reply: String, toolbox: AgentToolbox, workspace: ProjectWorkspace) {
        isGenerating = false
        streamingText = ""
        generation = nil
        if !reply.isEmpty { messages.append(ChatMessage(role: .assistant, content: reply)) }
        // Staged edits (also after Stop), or SEARCH/REPLACE blocks if the model wrote those instead.
        var plan = toolbox.plan()
        if plan.isEmpty {
            let blocks = EditBlockParser.parse(reply)
            if !blocks.isEmpty { plan = EditApplier.plan(blocks) { try? workspace.read($0) } }
        }
        if !plan.isEmpty || !plan.failures.isEmpty { pendingPlan = plan }
    }

    private func finish(reply: String, workspace: ProjectWorkspace) {
        isGenerating = false
        streamingText = ""
        generation = nil
        guard !reply.isEmpty else { return }
        messages.append(ChatMessage(role: .assistant, content: reply))
        let blocks = EditBlockParser.parse(reply)
        guard !blocks.isEmpty else { return }
        let plan = EditApplier.plan(blocks) { try? workspace.read($0) }
        if !plan.isEmpty || !plan.failures.isEmpty { pendingPlan = plan }
    }

    func stop() {
        generation?.cancel()
    }

    func apply(_ plan: EditPlan, to workspace: ProjectWorkspace) {
        var undo: [(path: String, before: String?)] = []
        for change in plan.changes {
            do {
                try workspace.write(change.path, contents: change.after)
                undo.append((change.path, change.before))
            } catch {
                errorMessage = "\(change.path): \(error.localizedDescription)"
            }
        }
        if let first = plan.changes.first?.path, workspace.openFile != first,
           !plan.changes.contains(where: { $0.path == workspace.openFile }) {
            workspace.open(first)
        }
        if !undo.isEmpty { undoStack.append(undo) }
        canUndo = !undoStack.isEmpty
        pendingPlan = nil
    }

    func undoLastApply(in workspace: ProjectWorkspace) {
        guard let last = undoStack.popLast() else { return }
        for item in last.reversed() {
            if let before = item.before {
                try? workspace.write(item.path, contents: before)
            } else {
                workspace.delete(item.path)
            }
        }
        canUndo = !undoStack.isEmpty
    }

    func clear() {
        stop()
        messages.removeAll()
        pendingPlan = nil
    }

    /// Removes `<think>…</think>` reasoning (Qwen3 and others) from visible output.
    nonisolated static func stripThinking(_ text: String) -> String {
        var result = text
        while let start = result.range(of: "<think>") {
            if let end = result.range(of: "</think>", range: start.upperBound..<result.endIndex) {
                result.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                result.removeSubrange(start.lowerBound..<result.endIndex) // still thinking
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
