import Foundation

/// A tool call from the model: `<tool_call>{"name": "...", "arguments": {...}}</tool_call>`
/// (the format Qwen models are trained on; cloud models follow it from the instructions).
struct ToolCall: @unchecked Sendable {
    let name: String
    let arguments: [String: Any]

    func string(_ key: String) -> String? { arguments[key] as? String }
    func int(_ key: String) -> Int? {
        if let n = arguments[key] as? NSNumber { return n.intValue }
        if let s = arguments[key] as? String { return Int(s) }
        return nil
    }
    func bool(_ key: String) -> Bool { (arguments[key] as? NSNumber)?.boolValue ?? (arguments[key] as? String == "true") }
}

enum ToolCallParser {
    static let open = "<tool_call>"
    static let close = "</tool_call>"
    /// Models sometimes invent the tool's answer; everything from here on is dropped.
    static let responseMarker = "<tool_response"

    struct Result {
        var calls: [ToolCall] = []
        /// Calls that couldn't be read, reported back to the model.
        var errors: [String] = []
        /// The reply with tool calls removed (and anything after an invented tool response).
        var text: String = ""
        /// The reply up to the end of the last tool call: what is kept in the conversation.
        var kept: String = ""
    }

    static func parse(_ reply: String) -> Result {
        var reply = reply
        if let fake = reply.range(of: responseMarker) { reply = String(reply[..<fake.lowerBound]) }
        var result = Result()
        var visible = ""
        var rest = Substring(reply)
        while let start = rest.range(of: open) {
            visible += rest[..<start.lowerBound]
            let afterOpen = rest[start.upperBound...]
            let body: Substring
            if let end = afterOpen.range(of: close) {
                body = afterOpen[..<end.lowerBound]
                rest = afterOpen[end.upperBound...]
            } else {
                body = afterOpen    // the model stopped before closing the tag
                rest = ""
            }
            switch decode(String(body)) {
            case .success(let call): result.calls.append(call)
            case .failure(let message): result.errors.append(message)
            }
        }
        visible += rest
        result.text = visible.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = reply.range(of: close, options: .backwards) {
            result.kept = String(reply[..<last.upperBound])
        } else {
            result.kept = reply
        }
        return result
    }

    private enum Decoded { case success(ToolCall), failure(String) }

    private static func decode(_ body: String) -> Decoded {
        var json = body.trimmingCharacters(in: .whitespacesAndNewlines)
        // Tolerate a Markdown fence around the JSON.
        if json.hasPrefix("```") {
            json = json.drop(while: { $0 != "\n" }).trimmingCharacters(in: .whitespacesAndNewlines)
            if json.hasSuffix("```") { json = String(json.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure("A tool call was not valid JSON: \(json.prefix(120))")
        }
        guard let name = object["name"] as? String, !name.isEmpty else {
            return .failure("A tool call has no \"name\".")
        }
        var arguments = object["arguments"] as? [String: Any] ?? object["parameters"] as? [String: Any] ?? [:]
        // Some models send arguments as a JSON string.
        if arguments.isEmpty, let text = object["arguments"] as? String, let data = text.data(using: .utf8),
           let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            arguments = decoded
        }
        return .success(ToolCall(name: name, arguments: arguments))
    }

    /// The reply as shown while it streams: tool calls hidden.
    static func visibleText(_ reply: String) -> String {
        parse(reply).text
    }
}

/// Runs code for the assistant's tools. Replaced in tests.
@MainActor
protocol AgentCodeRunning {
    func runJavaScript(_ code: String) async throws -> String
    func runPython(_ code: String) async throws -> String
    func runProject(at root: URL) async throws -> HeadlessRunner.RunReport
}

@MainActor
struct HeadlessCodeRunner: AgentCodeRunning {
    nonisolated init() {}   // usable as a default argument
    func runJavaScript(_ code: String) async throws -> String {
        try await HeadlessRunner().runJavaScript(code, input: nil, timeout: .seconds(15))
    }
    func runPython(_ code: String) async throws -> String {
        try await HeadlessRunner().runPython(code, input: nil, timeout: .seconds(90))
    }
    func runProject(at root: URL) async throws -> HeadlessRunner.RunReport {
        try await HeadlessRunner().runProjectReport(at: root, duration: .seconds(5))
    }
}

/// The assistant's tools. Reads see staged edits; edits are staged, never written: they become an
/// `EditPlan` for the user to review. Every path stays inside the project.
@MainActor
final class AgentToolbox {
    struct ToolResult: Equatable {
        /// What the model sees.
        var text: String
        /// One line for the chat, e.g. "Read app.js".
        var summary: String
        var isError = false
    }

    static let toolNames = ["list_files", "read_file", "grep", "edit_file", "write_file", "run_project", "run_js", "run_python"]

    let projectRoot: URL
    private let listFiles: () -> [String]
    private let readDisk: (String) -> String?
    var runner: any AgentCodeRunning
    /// Longest tool output given back to the model.
    var maxOutputChars: Int

    private(set) var staged: [String: String] = [:]
    private var stagedOrder: [String] = []

    init(projectRoot: URL, files: @escaping () -> [String], read: @escaping (String) -> String?,
         runner: any AgentCodeRunning = HeadlessCodeRunner(), maxOutputChars: Int = 12_000) {
        self.projectRoot = projectRoot
        self.listFiles = files
        self.readDisk = read
        self.runner = runner
        self.maxOutputChars = maxOutputChars
    }

    convenience init(workspace: ProjectWorkspace, maxOutputChars: Int) {
        self.init(projectRoot: workspace.project.url, files: { workspace.files },
                  read: { try? workspace.read($0) }, maxOutputChars: maxOutputChars)
    }

    // MARK: Files as the model sees them

    var files: [String] {
        let existing = listFiles()
        return existing + stagedOrder.filter { !existing.contains($0) }
    }

    func text(of path: String) -> String? { staged[path] ?? readDisk(path) }

    /// The staged edits, compared with the files on disk.
    func plan() -> EditPlan {
        EditPlan(changes: stagedOrder.compactMap { path in
            guard let after = staged[path] else { return nil }
            let before = readDisk(path)
            return before == after ? nil : .init(path: path, before: before, after: after)
        })
    }

    // MARK: Running tools

    func run(_ call: ToolCall) async -> ToolResult {
        do {
            switch call.name {
            case "list_files": return listFilesTool(call)
            case "read_file": return try readFileTool(call)
            case "grep": return try grepTool(call)
            case "edit_file": return try editFileTool(call)
            case "write_file": return try writeFileTool(call)
            case "run_project": return try await runProjectTool()
            case "run_js":
                let code = try required(call, "code")
                return await runCode("JavaScript") { try await self.runner.runJavaScript(code) }
            case "run_python":
                let code = try required(call, "code")
                return await runCode("Python") { try await self.runner.runPython(code) }
            default:
                return failure("Unknown tool \"\(call.name)\". Tools: \(Self.toolNames.joined(separator: ", ")).",
                               summary: "Unknown tool \(call.name)")
            }
        } catch let error as ToolError {
            return failure(error.message, summary: "\(Self.verb(call.name)) failed")
        } catch {
            return failure(error.localizedDescription, summary: "\(Self.verb(call.name)) failed")
        }
    }

    private struct ToolError: Error { let message: String }

    private func required(_ call: ToolCall, _ key: String) throws -> String {
        guard let value = call.string(key), !value.isEmpty else { throw ToolError(message: "\(call.name) needs \"\(key)\".") }
        return value
    }

    /// Normalises a model-supplied path; rejects anything outside the project or inside .git.
    private func safePath(_ raw: String) throws -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("./") { path.removeFirst(2) }
        guard let normalized = try? ProjectPaths.normalize(path) else {
            throw ToolError(message: "\"\(raw)\" is not a path inside the project.")
        }
        if normalized == ".git" || normalized.hasPrefix(".git/") {
            throw ToolError(message: "The .git folder is off limits.")
        }
        return normalized
    }

    private func failure(_ message: String, summary: String) -> ToolResult {
        ToolResult(text: "Error: \(message)", summary: summary, isError: true)
    }

    private func clip(_ text: String) -> String {
        guard text.count > maxOutputChars else { return text }
        return String(text.prefix(maxOutputChars)) + "\n… (output cut at \(maxOutputChars) characters)"
    }

    static func verb(_ tool: String) -> String {
        switch tool {
        case "list_files": return "Listing files"
        case "read_file": return "Reading"
        case "grep": return "Search"
        case "edit_file": return "Edit"
        case "write_file": return "Write"
        case "run_project": return "Run"
        case "run_js": return "JavaScript"
        case "run_python": return "Python"
        default: return tool
        }
    }

    // MARK: Tools

    private func listFilesTool(_ call: ToolCall) -> ToolResult {
        let pattern = call.string("glob") ?? call.string("pattern")
        var matches = files
        if let pattern, !pattern.isEmpty { matches = matches.filter { Self.glob(pattern, matches: $0) } }
        let text = matches.isEmpty ? "No files match." : matches.prefix(500).joined(separator: "\n")
        return ToolResult(text: clip(text), summary: "Listed \(matches.count) file\(matches.count == 1 ? "" : "s")")
    }

    private func readFileTool(_ call: ToolCall) throws -> ToolResult {
        let path = try safePath(try required(call, "path"))
        guard let content = text(of: path) else { throw ToolError(message: "\(path) does not exist.") }
        let lines = content.components(separatedBy: "\n")
        let first = max(1, call.int("start_line") ?? 1)
        let last = min(lines.count, call.int("end_line") ?? lines.count)
        guard first <= last else { throw ToolError(message: "\(path) has \(lines.count) lines.") }
        var out = ""
        var shownLast = first - 1
        for number in first...last {
            let line = "\(number)\t\(lines[number - 1])\n"
            if out.count + line.count > maxOutputChars { break }
            out += line
            shownLast = number
        }
        if shownLast < last {
            out += "… (stopped at line \(shownLast) of \(lines.count); read more with start_line)\n"
        }
        let range = first == 1 && shownLast == lines.count ? "" : " lines \(first)–\(shownLast)"
        return ToolResult(text: out, summary: "Read \(path)\(range)")
    }

    private func grepTool(_ call: ToolCall) throws -> ToolResult {
        let pattern = try required(call, "pattern")
        let options: NSRegularExpression.Options = call.bool("ignore_case") ? [.caseInsensitive] : []
        // An invalid regular expression is searched for literally.
        let regex: NSRegularExpression
        if let compiled = try? NSRegularExpression(pattern: pattern, options: options) {
            regex = compiled
        } else {
            regex = try NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: pattern), options: options)
        }
        let glob = call.string("glob")
        var results: [String] = []
        var total = 0
        for path in files where ProjectWorkspace.isEditable(path) {
            if let glob, !glob.isEmpty, !Self.glob(glob, matches: path) { continue }
            guard let content = text(of: path) else { continue }
            for (index, line) in content.components(separatedBy: "\n").enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                guard regex.firstMatch(in: line, range: range) != nil else { continue }
                total += 1
                if results.count < 80 {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    results.append("\(path):\(index + 1): \(trimmed.prefix(200))")
                }
            }
        }
        var text = results.isEmpty ? "No matches." : results.joined(separator: "\n")
        if total > results.count { text += "\n… (\(total - results.count) more matches)" }
        return ToolResult(text: clip(text), summary: "Searched for “\(pattern.prefix(40))” · \(total) match\(total == 1 ? "" : "es")")
    }

    private func editFileTool(_ call: ToolCall) throws -> ToolResult {
        let path = try safePath(try required(call, "path"))
        let old = call.string("old_text") ?? call.string("old") ?? ""
        let new = call.string("new_text") ?? call.string("new") ?? ""
        guard !old.isEmpty else { throw ToolError(message: "old_text is empty. To create or replace a whole file, use write_file.") }
        guard let content = text(of: path) else { throw ToolError(message: "\(path) does not exist. Use write_file to create it.") }
        let count = content.components(separatedBy: old).count - 1
        let updated: String
        if count == 1 {
            updated = content.replacingOccurrences(of: old, with: new)
        } else if count > 1 {
            throw ToolError(message: "old_text appears \(count) times in \(path). Include more surrounding lines so it is unique.")
        } else if let tolerant = EditApplier.replaceOnce(in: content, search: old, with: new) {
            updated = tolerant
        } else {
            throw ToolError(message: "old_text was not found in \(path). Read the file again and copy the lines exactly (without line numbers).")
        }
        stage(path, updated)
        return ToolResult(text: "Edited \(path) (staged for the user's review).", summary: "Edited \(path)")
    }

    private func writeFileTool(_ call: ToolCall) throws -> ToolResult {
        let path = try safePath(try required(call, "path"))
        guard let content = call.string("content") else { throw ToolError(message: "write_file needs \"content\".") }
        guard content.count <= 400_000 else { throw ToolError(message: "That file is too large.") }
        let existed = text(of: path) != nil
        stage(path, content.hasSuffix("\n") || content.isEmpty ? content : content + "\n")
        return ToolResult(text: "\(existed ? "Replaced" : "Created") \(path) (staged for the user's review).",
                          summary: "\(existed ? "Rewrote" : "Created") \(path)")
    }

    private func stage(_ path: String, _ content: String) {
        if staged[path] == nil { stagedOrder.append(path) }
        staged[path] = content
    }

    /// Runs a copy of the project with the staged edits, so the model can check its changes.
    private func runProjectTool() async throws -> ToolResult {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("cider-agent-\(UUID().uuidString)", isDirectory: true)
        let copy = base.appendingPathComponent("agent-preview", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        try fm.copyItem(at: projectRoot, to: copy)
        try? fm.removeItem(at: copy.appendingPathComponent(".git"))
        for (path, content) in staged {
            let url = try ProjectPaths.resolve(path, in: copy)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        guard fm.fileExists(atPath: copy.appendingPathComponent("index.html").path) else {
            throw ToolError(message: "The project has no index.html to run.")
        }
        let report = try await runner.runProject(at: copy)
        var parts: [String] = []
        if let output = report.output { parts.append("Output: \(output)") }
        parts.append(report.logs.isEmpty ? "Console: (nothing logged)" : "Console:\n" + report.logs.joined(separator: "\n"))
        parts.append(report.errors.isEmpty ? "Errors: none" : "Errors:\n" + report.errors.joined(separator: "\n"))
        let summary = report.errors.isEmpty ? "Ran the project · no errors"
            : "Ran the project · \(report.errors.count) error\(report.errors.count == 1 ? "" : "s")"
        return ToolResult(text: clip(parts.joined(separator: "\n")), summary: summary, isError: !report.errors.isEmpty)
    }

    private func runCode(_ language: String, _ body: () async throws -> String) async -> ToolResult {
        do {
            let output = try await body()
            return ToolResult(text: clip(output.isEmpty ? "(no output)" : output), summary: "Ran \(language)")
        } catch {
            return failure(error.localizedDescription, summary: "Ran \(language) · error")
        }
    }

    // MARK: Glob

    /// `*` matches within a folder, `**` across folders, `?` one character. A pattern without "/"
    /// matches file names in any folder ("*.js" matches "src/app.js").
    nonisolated static func glob(_ pattern: String, matches path: String) -> Bool {
        let subject = pattern.contains("/") ? path : (path as NSString).lastPathComponent
        var regex = "^"
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "*" {
                if i + 1 < chars.count, chars[i + 1] == "*" {
                    i += 1
                    if i + 1 < chars.count, chars[i + 1] == "/" {
                        i += 1
                        regex += "(?:.*/)?"     // "**/" — any folders, or none
                    } else {
                        regex += ".*"
                    }
                } else {
                    regex += "[^/]*"
                }
            } else if c == "?" {
                regex += "[^/]"
            } else {
                regex += NSRegularExpression.escapedPattern(for: String(c))
            }
            i += 1
        }
        regex += "$"
        return subject.range(of: regex, options: .regularExpression) != nil
    }
}
