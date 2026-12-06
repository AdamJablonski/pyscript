import XCTest
@testable import Cider

final class EditBlockTests: XCTestCase {
    func testParsesBlocksWithPathsAndFences() {
        let reply = """
        Here is the fix:

        app.js
        ```js
        <<<<<<< SEARCH
        let taps = 0;
        =======
        let taps = 10;
        >>>>>>> REPLACE
        ```

        ```css style.css
        <<<<<<< SEARCH
        =======
        body { color: red; }
        >>>>>>> REPLACE
        ```
        """
        let blocks = EditBlockParser.parse(reply)
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(blocks[0], EditBlock(path: "app.js", search: "let taps = 0;", replace: "let taps = 10;"))
        XCTAssertEqual(blocks[1].path, "style.css")
        XCTAssertTrue(blocks[1].isWholeFile)
    }

    func testCleanPathVariants() {
        XCTAssertEqual(EditBlockParser.cleanPath("`src/app.js`"), "src/app.js")
        XCTAssertEqual(EditBlockParser.cleanPath("**index.html**"), "index.html")
        XCTAssertEqual(EditBlockParser.cleanPath("File: main.py"), "main.py")
        XCTAssertEqual(EditBlockParser.cleanPath("### app.js"), "app.js")
        XCTAssertNil(EditBlockParser.cleanPath("Here is the change"))
        XCTAssertNil(EditBlockParser.cleanPath("../etc/passwd"))
        XCTAssertNil(EditBlockParser.cleanPath("```js"))
    }

    func testApplyExactWhitespaceTolerantNewFileAndFailure() {
        let files = ["app.js": "function a() {\n    return 1;\n}\n"]
        let blocks = [
            EditBlock(path: "app.js", search: "return 1;", replace: "return 2;"),
            EditBlock(path: "app.js", search: "function a() {\n  return 2;\n}", replace: "function a() {\n  return 3;\n}"),
            EditBlock(path: "new.js", search: "", replace: "export {}"),
            EditBlock(path: "app.js", search: "does not exist", replace: "x"),
            EditBlock(path: "missing.js", search: "x", replace: "y"),
        ]
        let plan = EditApplier.plan(blocks) { files[$0] }
        XCTAssertEqual(plan.changes.map(\.path), ["app.js", "new.js"])
        // Whitespace-tolerant match: lines are re-indented relative to the first matched line.
        XCTAssertEqual(plan.changes[0].after, "function a() {\n  return 3;\n}\n")
        XCTAssertNil(plan.changes[1].before)
        XCTAssertEqual(plan.changes[1].after, "export {}\n")
        XCTAssertEqual(plan.failures.count, 2)
    }

    func testUnchangedFileIsNotAChange() {
        let plan = EditApplier.plan([EditBlock(path: "a.js", search: "x", replace: "x")]) { _ in "x" }
        XCTAssertTrue(plan.isEmpty)
    }
}

final class LineDiffTests: XCTestCase {
    func testDiff() {
        let d = LineDiff.diff("a\nb\nc", "a\nB\nc\nd")
        XCTAssertEqual(d, [.same("a"), .removed("b"), .added("B"), .same("c"), .added("d")])
        XCTAssertEqual(LineDiff.diff("x", "x"), [.same("x")])
    }

    func testHunksCollapseUnchanged() {
        let old = (1...20).map(String.init).joined(separator: "\n")
        let new = old.replacingOccurrences(of: "\n10\n", with: "\nten\n")
        let hunks = LineDiff.hunks(LineDiff.diff(old, new), context: 1)
        XCTAssertEqual(hunks.first!, nil)
        XCTAssertEqual(hunks.compactMap { $0 }.count, 4) // 9, -10, +ten, 11
    }
}

@MainActor
final class AssistantLogicTests: XCTestCase {
    func testStripThinking() {
        XCTAssertEqual(AssistantViewModel.stripThinking("<think>hmm</think>\nAnswer"), "Answer")
        XCTAssertEqual(AssistantViewModel.stripThinking("<think>still going"), "")
        XCTAssertEqual(AssistantViewModel.stripThinking("plain"), "plain")
    }

    func testContextBuilderIncludesOpenFileErrorsAndBudget() {
        let files = ["index.html": "<h1>x</h1>", "app.js": "boom()", "big.js": String(repeating: "x", count: 50_000)]
        var builder = ContextBuilder()
        builder.budgetChars = 8_000
        let errors = [ConsoleEntry(level: .error, message: "boom is not defined", location: "app.js:1:1")]
        let messages = builder.messages(request: "fix it", history: [], files: files.keys.sorted(),
                                        openFile: "index.html", read: { files[$0] }, errors: errors)
        XCTAssertEqual(messages.first?.role, .system)
        let user = messages.last!.content
        XCTAssertTrue(user.contains("<h1>x</h1>"))
        XCTAssertTrue(user.contains("boom()"))
        XCTAssertTrue(user.contains("boom is not defined (at app.js:1:1)"))
        XCTAssertFalse(user.contains(String(repeating: "x", count: 10_000)))
        XCTAssertTrue(user.hasSuffix("Request: fix it"))
    }

    func testAssistantAppliesMockEditsAndUndoes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderAI-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let workspace = ProjectWorkspace(project: try store.create(name: "ai"))
        let assistant = AssistantViewModel()
        assistant.providerFactory = {
            MockProvider(reply: "app.js\n<<<<<<< SEARCH\nlet taps = 0;\n=======\nlet taps = 100;\n>>>>>>> REPLACE")
        }
        assistant.send("start at 100", workspace: workspace, errors: [])
        for _ in 0..<200 where assistant.isGenerating { try await Task.sleep(for: .milliseconds(20)) }
        let plan = try XCTUnwrap(assistant.pendingPlan)
        XCTAssertEqual(plan.changes.map(\.path), ["app.js"])
        assistant.apply(plan, to: workspace)
        XCTAssertTrue(try workspace.read("app.js").contains("let taps = 100;"))
        XCTAssertTrue(assistant.canUndo)
        assistant.undoLastApply(in: workspace)
        XCTAssertTrue(try workspace.read("app.js").contains("let taps = 0;"))
    }

    /// Even if an edit with an unsafe path reaches the apply step, nothing is written outside the project.
    func testApplyRejectsPathsOutsideProject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderAIPath-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let workspace = ProjectWorkspace(project: try store.create(name: "ai"))
        let assistant = AssistantViewModel()
        let plan = EditApplier.plan([EditBlock(path: "../evil.js", search: "", replace: "bad")]) { _ in nil }
        assistant.apply(plan, to: workspace)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("evil.js").path))
        XCTAssertNotNil(assistant.errorMessage)
        XCTAssertFalse(assistant.canUndo)
    }
}

final class RemoteProviderTests: XCTestCase {
    func testParseChunks() {
        XCTAssertEqual(RemoteProvider.parseChunk(#"{"choices":[{"delta":{"content":"hi"}}]}"#, kind: .openAICompatible), "hi")
        XCTAssertEqual(RemoteProvider.parseChunk(#"{"type":"content_block_delta","delta":{"type":"text_delta","text":"yo"}}"#, kind: .anthropic), "yo")
        XCTAssertNil(RemoteProvider.parseChunk(#"{"type":"message_start"}"#, kind: .anthropic))
    }

    func testAnthropicRequestShape() throws {
        let p = RemoteProvider(kind: .anthropic, baseURL: URL(string: "https://api.anthropic.com")!, model: "m", apiKey: "k")
        let r = try p.makeRequest([ChatMessage(role: .system, content: "sys"), ChatMessage(role: .user, content: "u")],
                                  options: GenerationOptions())
        XCTAssertEqual(r.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(r.value(forHTTPHeaderField: "x-api-key"), "k")
        let body = try JSONSerialization.jsonObject(with: r.httpBody!) as! [String: Any]
        XCTAssertEqual(body["system"] as? String, "sys")
        XCTAssertEqual((body["messages"] as? [[String: Any]])?.count, 1)
    }

    func testMissingKeyThrows() {
        let p = RemoteProvider(kind: .openAICompatible, baseURL: URL(string: "https://x.invalid")!, model: "m", apiKey: "")
        XCTAssertThrowsError(try p.makeRequest([], options: GenerationOptions()))
    }
}

final class ModelCatalogTests: XCTestCase {
    func testNeededFiles() {
        XCTAssertTrue(ModelCatalog.isNeeded("model.safetensors"))
        XCTAssertTrue(ModelCatalog.isNeeded("tokenizer.json"))
        XCTAssertTrue(ModelCatalog.isNeeded("chat_template.jinja"))
        XCTAssertFalse(ModelCatalog.isNeeded("README.md"))
        XCTAssertFalse(ModelCatalog.isNeeded("sub/model.safetensors"))
        XCTAssertFalse(ModelCatalog.isNeeded(".gitattributes"))
    }
}

final class DeviceProfileTests: XCTestCase {
    func testTiers() {
        // iPhone 14 Pro reports about 5.6 GB.
        XCTAssertEqual(DeviceProfile.forMemory(gb: 5.6).tier, .medium)
        XCTAssertEqual(DeviceProfile.forMemory(gb: 7.5).tier, .large)
        XCTAssertEqual(DeviceProfile.forMemory(gb: 3.7).tier, .small)
        XCTAssertLessThan(DeviceProfile.forMemory(gb: 5.6).maxKVSize, DeviceProfile.forMemory(gb: 7.5).maxKVSize)
    }

    func testRecommendedModelFor6GBIsQwen3_4B() {
        let six = DeviceProfile.forMemory(gb: 5.6)
        XCTAssertEqual(six.recommendedRepo(in: ModelCatalog.entries, memoryGB: 5.6), "mlx-community/Qwen3-4B-4bit")
        XCTAssertEqual(six.recommendedRepo(in: ModelCatalog.entries, memoryGB: 3.7),
                       "mlx-community/Qwen2.5-Coder-1.5B-Instruct-4bit")
    }
}

final class EditSummaryTests: XCTestCase {
    func testChatShowsEditsAsOneLine() {
        let reply = "Sure.\n\nindex.html\n<<<<<<< SEARCH\n<h1>A</h1>\n=======\n<h1>B</h1>\n>>>>>>> REPLACE\nDone."
        XCTAssertEqual(EditBlockParser.summarizingEdits(reply), "Sure.\n\n✎ Edit to index.html\nDone.")
        XCTAssertEqual(EditBlockParser.summarizingEdits("No edits here."), "No edits here.")
    }
}
