import Foundation

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case system, user, assistant }
    /// `.activity` lines ("Read app.js") are shown in the chat but never sent to the model.
    enum Kind: Equatable { case message, activity(isError: Bool) }
    var id = UUID()
    var role: Role
    var content: String
    var kind: Kind = .message

    private enum CodingKeys: String, CodingKey { case id, role, content }
}

/// Builds the prompt for coding requests within a small model's context budget.
struct ContextBuilder {
    /// Rough budget in characters (≈ 4 chars per token).
    var budgetChars = 24_000
    var maxFileChars = 12_000

    static let systemPrompt = """
    You are Cider's coding assistant on an iPhone. You help build small web apps \
    (HTML, CSS, JavaScript; Python via Pyodide) that run inside Cider.

    Rules:
    - Keep answers short. Prefer small, working changes.
    - To change files, reply with SEARCH/REPLACE blocks, exactly like this:

    app.js
    <<<<<<< SEARCH
    exact existing lines to find
    =======
    new lines
    >>>>>>> REPLACE

    - Put the file path alone on the line before each block.
    - SEARCH must copy existing lines exactly, including indentation. Keep it short but unique.
    - To create a new file, or rewrite a small file completely, leave SEARCH empty.
    - Do not use other diff formats. Do not repeat unchanged code outside blocks.
    - Apps start from index.html. Use relative paths. No build step, no npm; plain ES modules work.
    - Native helpers available in apps: \(CiderAPIDocs.summary)
    """

    func messages(request: String,
                  history: [ChatMessage],
                  files: [String],
                  openFile: String?,
                  read: (String) -> String?,
                  errors: [ConsoleEntry]) -> [ChatMessage] {
        var budget = budgetChars - Self.systemPrompt.count - request.count
        var sections: [String] = []

        // 1. Project outline.
        let outline = files.prefix(200).joined(separator: "\n")
        sections.append("Project files:\n\(outline)")
        budget -= outline.count + 20

        // 2. Recent runtime errors.
        if !errors.isEmpty {
            let text = errors.suffix(5).map { e in
                var s = "- \(e.message)"
                if let loc = e.location { s += " (at \(loc))" }
                if let stack = e.stack { s += "\n  \(stack.prefix(400))" }
                return s
            }.joined(separator: "\n")
            sections.append("Runtime errors:\n\(text)")
            budget -= text.count + 20
        }

        // 3. Open file, then files mentioned in the request or errors, then other small text files.
        var included: Set<String> = []
        func include(_ path: String) {
            guard !included.contains(path), budget > 500, let content = read(path) else { return }
            let clipped = content.count > maxFileChars ? String(content.prefix(maxFileChars)) + "\n… (truncated)" : content
            guard clipped.count + 40 < budget else { return }
            sections.append("\(path)\n```\n\(clipped)\n```")
            budget -= clipped.count + 40
            included.insert(path)
        }
        if let openFile { include(openFile) }
        let mentionText = request + errors.map { "\($0.message) \($0.location ?? "")" }.joined(separator: " ")
        for path in files where mentionText.contains((path as NSString).lastPathComponent) { include(path) }
        for path in files where ProjectWorkspace.isEditable(path) { include(path) }

        var result = [ChatMessage(role: .system, content: Self.systemPrompt)]
        // Keep recent history within what's left.
        var historyBudget = max(0, budget)
        var kept: [ChatMessage] = []
        for message in history.reversed() where message.role != .system && message.kind == .message {
            guard message.content.count <= historyBudget else { break }
            historyBudget -= message.content.count
            kept.insert(message, at: 0)
        }
        result += kept
        let open = openFile.map { "The open file is \($0).\n\n" } ?? ""
        result.append(ChatMessage(role: .user, content: "\(sections.joined(separator: "\n\n"))\n\n\(open)Request: \(request)"))
        return result
    }

    static func fixRequest(for errors: [ConsoleEntry]) -> String {
        let first = errors.last.map { e in "\(e.message)\(e.location.map { " at \($0)" } ?? "")" } ?? "the error"
        return "The app shows this error when it runs: \(first). Find the cause and fix it."
    }
}

/// Short description of `window.cider` for prompts (kept in sync with cider-bridge.js).
enum CiderAPIDocs {
    static let summary = """
    cider.haptic("light"|"medium"|"heavy"|"success"|"warning"|"error");     await cider.files.read(path) / write(path, text) / list() (paths relative to the project);     await cider.clipboard.read() / write(text); await cider.share(text);     await cider.notify(title, body); await cider.location() → {latitude, longitude};     await cider.runShortcut(name, input) → text; await cider.shortcut.input() and     cider.shortcut.output(value) when run from Shortcuts; await cider.runPython(code)     (Pyodide; or <script type="text/python" src="main.py">, where `from js import document, cider` works; \
    imports of numpy/pandas/matplotlib load automatically, `import helpers` loads helpers.py from the project, \
    other PyPI packages go in requirements.txt; render matplotlib with savefig to a data: URL)
    """
}
