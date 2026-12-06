import XCTest
@testable import Cider

/// Replies from a script, one per request, and records what the model was sent.
final class ScriptedProvider: LLMProvider, @unchecked Sendable {
    let id = "scripted"
    let displayName = "Scripted"
    private let lock = NSLock()
    private var replies: [String]
    private(set) var received: [[ChatMessage]] = []
    private(set) var receivedOptions: [GenerationOptions] = []

    init(_ replies: [String]) { self.replies = replies }

    func stream(_ messages: [ChatMessage], options: GenerationOptions) -> AsyncThrowingStream<String, Error> {
        lock.lock()
        received.append(messages)
        receivedOptions.append(options)
        let reply = replies.isEmpty ? "Done." : replies.removeFirst()
        lock.unlock()
        return AsyncThrowingStream { continuation in
            // Small chunks, like a real stream.
            var rest = Substring(reply)
            while !rest.isEmpty {
                continuation.yield(String(rest.prefix(7)))
                rest = rest.dropFirst(7)
            }
            continuation.finish()
        }
    }
}

/// Records code the tools would run.
@MainActor
final class FakeCodeRunner: AgentCodeRunning {
    var projectCopies: [[String: String]] = []
    var report = HeadlessRunner.RunReport(output: nil, logs: ["started"], errors: [])

    func runJavaScript(_ code: String) async throws -> String { "js:\(code)" }
    func runPython(_ code: String) async throws -> String { "py:\(code)" }
    func runProject(at root: URL) async throws -> HeadlessRunner.RunReport {
        var files: [String: String] = [:]
        let base = root.resolvingSymlinksInPath().path + "/"
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let url as URL in e where !url.hasDirectoryPath {
                files[String(url.resolvingSymlinksInPath().path.dropFirst(base.count))] = try? String(contentsOf: url, encoding: .utf8)
            }
        }
        projectCopies.append(files)
        return report
    }
}

final class ToolCallParserTests: XCTestCase {
    func testParsesCallsAndKeepsText() {
        let reply = """
        Let me look.
        <tool_call>
        {"name": "read_file", "arguments": {"path": "app.js"}}
        </tool_call>
        <tool_call>{"name": "grep", "arguments": {"pattern": "taps", "ignore_case": true}}</tool_call>
        """
        let result = ToolCallParser.parse(reply)
        XCTAssertEqual(result.calls.map(\.name), ["read_file", "grep"])
        XCTAssertEqual(result.calls[0].string("path"), "app.js")
        XCTAssertTrue(result.calls[1].bool("ignore_case"))
        XCTAssertEqual(result.text, "Let me look.")
        XCTAssertTrue(result.errors.isEmpty)
    }

    func testToleratesFencesUnclosedTagsAndStringArguments() {
        let fenced = ToolCallParser.parse("<tool_call>\n```json\n{\"name\": \"list_files\", \"arguments\": {}}\n```\n</tool_call>")
        XCTAssertEqual(fenced.calls.first?.name, "list_files")
        let unclosed = ToolCallParser.parse("<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.js\"}}")
        XCTAssertEqual(unclosed.calls.first?.string("path"), "a.js")
        let stringArgs = ToolCallParser.parse(#"<tool_call>{"name": "read_file", "arguments": "{\"path\": \"b.js\"}"}</tool_call>"#)
        XCTAssertEqual(stringArgs.calls.first?.string("path"), "b.js")
    }

    func testInvalidCallsAreReportedNotRun() {
        let result = ToolCallParser.parse("<tool_call>{not json}</tool_call><tool_call>{\"arguments\": {}}</tool_call>")
        XCTAssertTrue(result.calls.isEmpty)
        XCTAssertEqual(result.errors.count, 2)
    }

    func testInventedToolResponsesAreDropped() {
        let reply = """
        <tool_call>{"name": "read_file", "arguments": {"path": "a.js"}}</tool_call>
        <tool_response>fake contents</tool_response>
        <tool_call>{"name": "write_file", "arguments": {"path": "a.js", "content": "x"}}</tool_call>
        """
        let result = ToolCallParser.parse(reply)
        XCTAssertEqual(result.calls.map(\.name), ["read_file"])
        XCTAssertFalse(result.kept.contains("fake"))
        XCTAssertTrue(result.kept.hasSuffix("</tool_call>"))
    }

    func testPlainReplyHasNoCalls() {
        let result = ToolCallParser.parse("All done: I renamed the heading.")
        XCTAssertTrue(result.calls.isEmpty)
        XCTAssertEqual(result.text, "All done: I renamed the heading.")
    }

    func testGlob() {
        XCTAssertTrue(AgentToolbox.glob("*.js", matches: "src/app.js"))
        XCTAssertFalse(AgentToolbox.glob("*.js", matches: "app.json"))
        XCTAssertTrue(AgentToolbox.glob("src/*.js", matches: "src/app.js"))
        XCTAssertFalse(AgentToolbox.glob("src/*.js", matches: "src/lib/x.js"))
        XCTAssertTrue(AgentToolbox.glob("src/**/x.js", matches: "src/lib/deep/x.js"))
        XCTAssertTrue(AgentToolbox.glob("src/**/x.js", matches: "src/x.js"))
        XCTAssertFalse(AgentToolbox.glob("src/**/x.js", matches: "src/foox.js"))
        XCTAssertTrue(AgentToolbox.glob("?.py", matches: "a.py"))
        XCTAssertTrue(AgentToolbox.glob("**", matches: "any/thing.txt"))
    }
}

@MainActor
final class AgentToolboxTests: XCTestCase {
    private var root: URL!
    private var disk: [String: String] = [:]
    private var runner: FakeCodeRunner!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderAgent-\(UUID().uuidString)")
        disk = [
            "index.html": "<h1>To-do</h1>\n<script src=\"app.js\"></script>\n",
            "app.js": "let taps = 0;\nfunction tap() {\n  taps += 1;\n}\n// taps end\n",
            "src/util.js": "export const Taps = 1;\n",
            ".git/config": "[core]\n",
        ]
        for (path, text) in disk {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        runner = FakeCodeRunner()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeToolbox(maxOutput: Int = 12_000) -> AgentToolbox {
        let files = disk.keys.filter { !$0.hasPrefix(".git") }.sorted()
        let snapshot = disk
        return AgentToolbox(projectRoot: root, files: { files }, read: { snapshot[$0] }, runner: runner,
                            maxOutputChars: maxOutput)
    }

    private func call(_ name: String, _ arguments: [String: Any] = [:]) -> ToolCall {
        ToolCall(name: name, arguments: arguments)
    }

    func testListAndReadWithLineNumbersAndRanges() async {
        let box = makeToolbox()
        let list = await box.run(call("list_files", ["glob": "*.js"]))
        XCTAssertEqual(list.text, "app.js\nsrc/util.js")
        let read = await box.run(call("read_file", ["path": "app.js", "start_line": 2, "end_line": 3]))
        XCTAssertEqual(read.text, "2\tfunction tap() {\n3\t  taps += 1;\n")
        XCTAssertEqual(read.summary, "Read app.js lines 2–3")
        let long = await makeToolbox(maxOutput: 30).run(call("read_file", ["path": "app.js"]))
        XCTAssertTrue(long.text.contains("read more with start_line"))
        let missing = await box.run(call("read_file", ["path": "nope.js"]))
        XCTAssertTrue(missing.isError)
    }

    func testGrepRegexLiteralFallbackCaseAndGlob() async {
        let box = makeToolbox()
        let regex = await box.run(call("grep", ["pattern": "taps \\+= \\d"]))
        XCTAssertEqual(regex.text, "app.js:3: taps += 1;")
        let literal = await box.run(call("grep", ["pattern": "tap("]))   // invalid regex → literal search
        XCTAssertEqual(literal.text, "app.js:2: function tap() {")
        let caseless = await box.run(call("grep", ["pattern": "TAPS", "ignore_case": true, "glob": "src/*"]))
        XCTAssertEqual(caseless.text, "src/util.js:1: export const Taps = 1;")
        let none = await box.run(call("grep", ["pattern": "zebra"]))
        XCTAssertEqual(none.text, "No matches.")
    }

    func testEditsAreStagedAndReadBackButNotWritten() async throws {
        let box = makeToolbox()
        let edit = await box.run(call("edit_file", ["path": "app.js", "old_text": "let taps = 0;", "new_text": "let taps = 10;"]))
        XCTAssertFalse(edit.isError, edit.text)
        // Later reads see the edit; the file on disk does not change.
        let read = await box.run(call("read_file", ["path": "app.js", "end_line": 1]))
        XCTAssertEqual(read.text, "1\tlet taps = 10;\n")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("app.js"), encoding: .utf8), disk["app.js"])

        _ = await box.run(call("write_file", ["path": "notes/new.md", "content": "# New"]))
        let plan = box.plan()
        XCTAssertEqual(plan.changes.map(\.path), ["app.js", "notes/new.md"])
        XCTAssertEqual(plan.changes[0].before, disk["app.js"])
        XCTAssertTrue(plan.changes[0].after.hasPrefix("let taps = 10;\n"))
        XCTAssertNil(plan.changes[1].before)
        XCTAssertEqual(plan.changes[1].after, "# New\n")
        XCTAssertTrue(box.files.contains("notes/new.md"))
    }

    func testEditNeedsAUniqueMatch() async {
        let box = makeToolbox()
        let ambiguous = await box.run(call("edit_file", ["path": "app.js", "old_text": "taps", "new_text": "count"]))
        XCTAssertTrue(ambiguous.isError)
        XCTAssertTrue(ambiguous.text.contains("appears 3 times"), ambiguous.text)
        let missing = await box.run(call("edit_file", ["path": "app.js", "old_text": "nothing like this", "new_text": "x"]))
        XCTAssertTrue(missing.isError)
        // Indentation differences are tolerated, as with SEARCH/REPLACE.
        let tolerant = await box.run(call("edit_file", ["path": "app.js",
                                                         "old_text": "function tap() {\n    taps += 1;\n}",
                                                         "new_text": "function tap() {\n    taps += 2;\n}"]))
        XCTAssertFalse(tolerant.isError, tolerant.text)
        XCTAssertTrue(box.plan().changes.first?.after.contains("taps += 2;") == true)
        let empty = await box.run(call("edit_file", ["path": "app.js", "old_text": "", "new_text": "x"]))
        XCTAssertTrue(empty.isError)
        XCTAssertTrue(box.plan().changes.allSatisfy { $0.path == "app.js" })
    }

    func testPathsStayInsideTheProjectAndOutOfGit() async {
        let box = makeToolbox()
        for path in ["../outside.js", "/etc/hosts", "a/../../b", ".git/config", ".git/hooks/pre-commit", "~/x"] {
            let read = await box.run(call("read_file", ["path": path]))
            let write = await box.run(call("write_file", ["path": path, "content": "x"]))
            XCTAssertTrue(write.isError || path == "/etc/hosts" || path == "~/x", "write \(path): \(write.text)")
            XCTAssertTrue(read.isError, "read \(path): \(read.text)")
        }
        // "/etc/hosts" and "~/x" are taken as project-relative paths, never as system paths.
        XCTAssertEqual(Set(box.plan().changes.map(\.path)), ["etc/hosts", "~/x"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.deletingLastPathComponent().appendingPathComponent("outside.js").path))
    }

    func testRunProjectUsesACopyWithStagedEditsAndWithoutGit() async throws {
        let box = makeToolbox()
        _ = await box.run(call("edit_file", ["path": "index.html", "old_text": "<h1>To-do</h1>", "new_text": "<h1>Train</h1>"]))
        runner.report = .init(output: nil, logs: ["hello"], errors: ["ReferenceError: x is not defined (app.js:3)"])
        let result = await box.run(call("run_project"))
        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("hello") && result.text.contains("ReferenceError"), result.text)
        XCTAssertEqual(result.summary, "Ran the project · 1 error")
        let copy = try XCTUnwrap(runner.projectCopies.first)
        XCTAssertTrue(copy["index.html"]?.contains("<h1>Train</h1>") == true)
        XCTAssertNil(copy[".git/config"])
        // The project itself is untouched.
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("index.html"), encoding: .utf8), disk["index.html"])
    }

    func testCodeToolsAndUnknownTool() async {
        let box = makeToolbox()
        let js = await box.run(call("run_js", ["code": "return 1"]))
        XCTAssertEqual(js.text, "js:return 1")
        let py = await box.run(call("run_python", ["code": "1+1"]))
        XCTAssertEqual(py.text, "py:1+1")
        let missing = await box.run(call("run_js"))
        XCTAssertTrue(missing.isError)
        let unknown = await box.run(call("bash", ["command": "rm -rf /"]))
        XCTAssertTrue(unknown.isError)
        XCTAssertTrue(unknown.text.contains("Unknown tool"))
    }
}

@MainActor
final class AgentLoopTests: XCTestCase {
    private func toolbox(_ files: [String: String], runner: FakeCodeRunner = FakeCodeRunner()) -> AgentToolbox {
        AgentToolbox(projectRoot: FileManager.default.temporaryDirectory, files: { files.keys.sorted() },
                     read: { files[$0] }, runner: runner)
    }

    func testReadEditThenAnswer() async throws {
        let provider = ScriptedProvider([
            #"<tool_call>{"name": "read_file", "arguments": {"path": "app.js"}}</tool_call>"#,
            #"<tool_call>{"name": "edit_file", "arguments": {"path": "app.js", "old_text": "let taps = 0;", "new_text": "let taps = 100;"}}</tool_call>"#,
            "I changed the starting count to 100.",
        ])
        let box = toolbox(["app.js": "let taps = 0;\n"])
        var activity: [String] = []
        let outcome = try await AgentLoop().run(provider: provider, messages: [ChatMessage(role: .user, content: "start at 100")],
                                                toolbox: box, onActivity: { activity.append($0.summary) }, onText: { _ in })
        XCTAssertEqual(outcome.text, "I changed the starting count to 100.")
        XCTAssertEqual(outcome.steps, 2)
        XCTAssertEqual(activity, ["Read app.js", "Edited app.js"])
        XCTAssertEqual(box.plan().changes.first?.after, "let taps = 100;\n")
        // The model saw the real file contents in the tool response.
        let second = try XCTUnwrap(provider.received.dropFirst().first)
        XCTAssertEqual(second.last?.role, .user)
        XCTAssertTrue(second.last?.content.contains("<tool_response name=\"read_file\">\n1\tlet taps = 0;") == true)
        XCTAssertEqual(second[second.count - 2].role, .assistant)
        XCTAssertEqual(provider.receivedOptions.first?.stop, [ToolCallParser.responseMarker])
    }

    func testStopsAtTheStepLimit() async throws {
        let call = #"<tool_call>{"name": "list_files", "arguments": {}}</tool_call>"#
        let provider = ScriptedProvider(Array(repeating: call, count: 10))
        var loop = AgentLoop()
        loop.maxSteps = 2
        var runs = 0
        let outcome = try await loop.run(provider: provider, messages: [ChatMessage(role: .user, content: "go")],
                                         toolbox: toolbox(["a.js": ""]), onActivity: { _ in runs += 1 }, onText: { _ in })
        XCTAssertTrue(outcome.stoppedAtLimit)
        XCTAssertEqual(runs, 2, "tools must not run after the limit")
        XCTAssertEqual(provider.received.count, 3)
        XCTAssertTrue(provider.received[2].last?.content.contains("used all 2 tool rounds") == true)
    }

    func testBadCallsAreReportedToTheModel() async throws {
        let provider = ScriptedProvider(["<tool_call>{oops}</tool_call>", "Sorry, done."])
        let outcome = try await AgentLoop().run(provider: provider, messages: [ChatMessage(role: .user, content: "go")],
                                                toolbox: toolbox([:]), onActivity: { _ in }, onText: { _ in })
        XCTAssertEqual(outcome.text, "Sorry, done.")
        XCTAssertTrue(provider.received[1].last?.content.contains("not valid JSON") == true)
    }

    func testOldToolOutputIsShortenedToFitTheBudget() {
        let big = String(repeating: "x", count: 5_000)
        let messages = [
            ChatMessage(role: .system, content: "system"),
            ChatMessage(role: .user, content: "request"),
            ChatMessage(role: .assistant, content: "<tool_call>1</tool_call>"),
            ChatMessage(role: .user, content: "<tool_response>\(big)</tool_response>"),
            ChatMessage(role: .assistant, content: "<tool_call>2</tool_call>"),
            ChatMessage(role: .user, content: "<tool_response>\(big)</tool_response>"),
        ]
        let fitted = AgentLoop.fit(messages, budget: 7_000)
        XCTAssertEqual(fitted[1].content, "request")
        XCTAssertTrue(fitted[3].content.contains("removed to save space"))
        XCTAssertEqual(fitted[5].content, messages[5].content, "the latest result is kept")
        XCTAssertLessThanOrEqual(fitted.reduce(0) { $0 + $1.content.count }, 7_000)
    }

    func testModeDefaults() {
        XCTAssertTrue(AgentMode.auto.usesTools(for: .remote))
        XCTAssertFalse(AgentMode.auto.usesTools(for: .local(repo: "x")))
        XCTAssertFalse(AgentMode.auto.usesTools(for: .mock))
        XCTAssertTrue(AgentMode.on.usesTools(for: .local(repo: "x")))
        XCTAssertFalse(AgentMode.off.usesTools(for: .remote))
    }

    func testRemoteRequestsCarryStopSequences() throws {
        let options = GenerationOptions(stop: ["<tool_response"])
        let anthropic = RemoteProvider(kind: .anthropic, baseURL: URL(string: "https://api.anthropic.com")!, model: "m", apiKey: "k")
        let a = try JSONSerialization.jsonObject(with: anthropic.makeRequest([], options: options).httpBody!) as! [String: Any]
        XCTAssertEqual(a["stop_sequences"] as? [String], ["<tool_response"])
        let openAI = RemoteProvider(kind: .openAICompatible, baseURL: URL(string: "https://x.invalid/v1")!, model: "m", apiKey: "k")
        let o = try JSONSerialization.jsonObject(with: openAI.makeRequest([], options: options).httpBody!) as! [String: Any]
        XCTAssertEqual(o["stop"] as? [String], ["<tool_response"])
        let plain = try JSONSerialization.jsonObject(with: openAI.makeRequest([], options: GenerationOptions()).httpBody!) as! [String: Any]
        XCTAssertNil(plain["stop"])
    }
}

@MainActor
final class AgentAssistantTests: XCTestCase {
    func testAssistantWithToolsShowsStepsAndOffersStagedEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderAgentVM-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = ProjectWorkspace(project: try ProjectStore(root: root).create(name: "ai"))
        let provider = ScriptedProvider([
            #"<tool_call>{"name": "grep", "arguments": {"pattern": "let taps"}}</tool_call>"#,
            #"<tool_call>{"name": "edit_file", "arguments": {"path": "app.js", "old_text": "let taps = 0;", "new_text": "let taps = 5;"}}</tool_call>"#,
            "Done: the counter starts at 5.",
        ])
        let assistant = AssistantViewModel()
        assistant.providerFactory = { provider }
        assistant.usesTools = { true }
        assistant.codeRunner = { FakeCodeRunner() }
        assistant.send("start at 5", workspace: workspace, errors: [])
        for _ in 0..<300 where assistant.isGenerating { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertEqual(assistant.messages.map(\.kind), [.message, .activity(isError: false), .activity(isError: false), .message])
        XCTAssertEqual(assistant.messages.last?.content, "Done: the counter starts at 5.")
        let plan = try XCTUnwrap(assistant.pendingPlan)
        XCTAssertEqual(plan.changes.map(\.path), ["app.js"])
        XCTAssertFalse(try workspace.read("app.js").contains("let taps = 5;"), "nothing is written before Apply")
        assistant.apply(plan, to: workspace)
        XCTAssertTrue(try workspace.read("app.js").contains("let taps = 5;"))

        // The next request's history has the chat but not the tool steps.
        assistant.send("thanks", workspace: workspace, errors: [])
        for _ in 0..<300 where assistant.isGenerating { try await Task.sleep(for: .milliseconds(10)) }
        let sent = try XCTUnwrap(provider.received.last)
        XCTAssertFalse(sent.contains { $0.content.hasPrefix("Searched for") || $0.content.hasPrefix("Edited ") })
        XCTAssertTrue(sent.contains { $0.content == "Done: the counter starts at 5." })
    }

    /// The real runner: a JavaScript snippet and a project with an error.
    func testRealCodeRunner() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderAgentRun-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "<!doctype html><script>console.log('hi from app'); missingFunction();</script>"
            .write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        let box = AgentToolbox(projectRoot: root, files: { ["index.html"] }, read: { _ in nil })
        let js = await box.run(ToolCall(name: "run_js", arguments: ["code": "return [1, 2, 3].map(x => x * 2).join(',')"]))
        XCTAssertEqual(js.text, "2,4,6")
        let run = await box.run(ToolCall(name: "run_project", arguments: [:]))
        XCTAssertTrue(run.text.contains("hi from app"), run.text)
        XCTAssertTrue(run.text.contains("missingFunction"), run.text)
        XCTAssertTrue(run.isError)
    }
}
