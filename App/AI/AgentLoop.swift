import Foundation

/// When the assistant may use tools (read, search, edit, run). Small on-device models are
/// unreliable at multi-step tool use, so "auto" uses tools only with cloud models.
enum AgentMode: String, CaseIterable, Identifiable {
    case auto, on, off
    var id: String { rawValue }

    static let defaultsKey = "ai.toolMode"

    static var current: AgentMode {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(AgentMode.init) ?? .auto }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }

    var title: String {
        switch self {
        case .auto: return "Automatic"
        case .on: return "Always"
        case .off: return "Never"
        }
    }

    func usesTools(for choice: ProviderChoice) -> Bool {
        switch self {
        case .on: return true
        case .off: return false
        case .auto:
            if case .remote = choice { return true }
            return false
        }
    }
}

/// Talks to the model until it stops calling tools: each reply's tool calls are run and their
/// results sent back, up to `maxSteps` rounds.
@MainActor
struct AgentLoop {
    var maxSteps = 10
    /// At most this many tool calls are run from one reply.
    var maxCallsPerStep = 6
    /// The conversation is kept under this many characters by shortening old tool results.
    var budgetChars = 120_000
    var options = GenerationOptions(maxTokens: 4_000, temperature: 0.2, stop: [ToolCallParser.responseMarker])

    struct Outcome {
        var text: String
        var steps: Int
        var stoppedAtLimit: Bool
    }

    func run(provider: any LLMProvider,
             messages initial: [ChatMessage],
             toolbox: AgentToolbox,
             onActivity: (AgentToolbox.ToolResult) -> Void,
             onText: (String) -> Void) async throws -> Outcome {
        var messages = initial
        var steps = 0
        while true {
            try Task.checkCancellation()
            var reply = ""
            for try await chunk in provider.stream(messages, options: options) {
                reply += chunk
                onText(ToolCallParser.visibleText(AssistantViewModel.stripThinking(reply)))
                // The model is inventing a tool result: stop and run the real tool instead.
                if reply.contains(ToolCallParser.responseMarker) { break }
            }
            let parsed = ToolCallParser.parse(AssistantViewModel.stripThinking(reply))
            if parsed.calls.isEmpty && parsed.errors.isEmpty {
                return Outcome(text: parsed.text, steps: steps, stoppedAtLimit: false)
            }
            if steps >= maxSteps {
                // Still calling tools after the last round: stop without running them.
                return Outcome(text: parsed.text, steps: steps, stoppedAtLimit: true)
            }
            steps += 1
            messages.append(ChatMessage(role: .assistant, content: parsed.kept))

            var responses: [String] = parsed.errors.map { "<tool_response name=\"error\">\n\($0)\n</tool_response>" }
            for (index, call) in parsed.calls.enumerated() {
                try Task.checkCancellation()
                guard index < maxCallsPerStep else {
                    responses.append("<tool_response name=\"\(call.name)\">\nSkipped: at most \(maxCallsPerStep) tool calls per reply.\n</tool_response>")
                    continue
                }
                let result = await toolbox.run(call)
                onActivity(result)
                responses.append("<tool_response name=\"\(call.name)\">\n\(result.text)\n</tool_response>")
            }
            if steps >= maxSteps {
                // One last reply without tools, so the user gets a summary.
                responses.append("You have used all \(maxSteps) tool rounds. Reply now with a short summary for the user, without tool calls.")
            }
            messages.append(ChatMessage(role: .user, content: responses.joined(separator: "\n")))
            messages = Self.fit(messages, budget: budgetChars)
        }
    }

    /// Shortens the oldest tool results until the conversation fits. The system prompt, the
    /// request and the latest round are never shortened.
    static func fit(_ messages: [ChatMessage], budget: Int) -> [ChatMessage] {
        var result = messages
        var total = result.reduce(0) { $0 + $1.content.count }
        guard total > budget else { return result }
        let placeholder = "<tool_response>\n(Earlier tool output removed to save space. Run the tool again if you need it.)\n</tool_response>"
        // Indexes of tool-result messages: user messages after the first request, except the last one.
        let firstRequest = result.firstIndex { $0.role == .user } ?? 0
        for index in result.indices where index > firstRequest && index < result.count - 1 && result[index].role == .user {
            guard total > budget else { break }
            let old = result[index].content.count
            guard old > placeholder.count else { continue }
            result[index].content = placeholder
            total -= old - placeholder.count
        }
        return result
    }
}

extension ContextBuilder {
    static let agentSystemPrompt = """
    You are Cider's coding assistant on an iPhone. You help build small web apps \
    (HTML, CSS, JavaScript; Python via Pyodide) that run inside Cider. You work in the user's \
    project with tools.

    To use a tool, write exactly:
    <tool_call>
    {"name": "read_file", "arguments": {"path": "app.js"}}
    </tool_call>
    You may make several tool calls in one reply. Then stop: the results come back in \
    <tool_response> blocks. Never write a <tool_response> yourself.

    Tools:
    - list_files {"glob"?: "*.js"} — project files (glob without "/" matches file names in any folder)
    - read_file {"path", "start_line"?, "end_line"?} — a file with line numbers (the numbers are not part of the file)
    - grep {"pattern", "glob"?, "ignore_case"?} — regular-expression search; returns path:line: text
    - edit_file {"path", "old_text", "new_text"} — replace text that appears exactly once; copy old_text exactly
    - write_file {"path", "content"} — create a file or replace all of it
    - run_project {} — run index.html with your edits for 5 seconds; returns console output and errors
    - run_js {"code"} — run JavaScript in an empty page; `return` a value
    - run_python {"code"} — run Python (Pyodide); returns printed output and the last value

    Rules:
    - Read before you edit. Keep changes small and focused on the request.
    - Edits are not saved: the user reviews and applies them after you finish.
    - After changing code, use run_project when it helps to check for errors.
    - Paths are relative to the project. Apps start from index.html. No build step or npm.
    - When done, reply without tool calls: a few sentences saying what you changed and why.
    - Native helpers available in apps: \(CiderAPIDocs.summary)
    """

    /// The first messages of a tool-using request: the files are read with tools, so only the
    /// file list, errors and the open file are included.
    func agentMessages(request: String,
                       history: [ChatMessage],
                       files: [String],
                       openFile: String?,
                       read: (String) -> String?,
                       errors: [ConsoleEntry]) -> [ChatMessage] {
        var sections = ["Project files:\n" + files.prefix(200).joined(separator: "\n")]
        if !errors.isEmpty {
            sections.append("Runtime errors:\n" + errors.suffix(5).map { e in
                "- \(e.message)" + (e.location.map { " (at \($0))" } ?? "")
            }.joined(separator: "\n"))
        }
        if let openFile, let content = read(openFile), content.count <= maxFileChars {
            sections.append("The open file, \(openFile):\n```\n\(content)\n```")
        } else if let openFile {
            sections.append("The open file is \(openFile).")
        }
        var result = [ChatMessage(role: .system, content: Self.agentSystemPrompt)]
        var historyBudget = max(0, budgetChars / 4)
        var kept: [ChatMessage] = []
        for message in history.reversed() where message.role != .system && message.kind == .message {
            guard message.content.count <= historyBudget else { break }
            historyBudget -= message.content.count
            kept.insert(message, at: 0)
        }
        result += kept
        result.append(ChatMessage(role: .user, content: sections.joined(separator: "\n\n") + "\n\nRequest: \(request)"))
        return result
    }
}
