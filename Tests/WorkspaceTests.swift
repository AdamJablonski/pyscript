import XCTest
@testable import Cider

@MainActor
final class WorkspaceTests: XCTestCase {
    var root: URL!
    var store: ProjectStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CiderWS-\(UUID().uuidString)", isDirectory: true)
        store = ProjectStore(root: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testFileTreeFoldersFirstAndNested() {
        let tree = FileNode.tree(files: ["index.html", "src/app.js", "src/lib/util.js", "a.css"],
                                 directories: ["src", "src/lib", "empty"])
        XCTAssertEqual(tree.map(\.name), ["empty", "src", "a.css", "index.html"])
        let src = tree[1]
        XCTAssertTrue(src.isDirectory)
        XCTAssertEqual(src.children?.map(\.path), ["src/lib", "src/app.js"])
        XCTAssertEqual(src.children?.first?.children?.map(\.path), ["src/lib/util.js"])
        XCTAssertEqual(tree[0].children?.count, 0)
    }

    func testDocumentVersionChangesOnlyOnOpen() throws {
        let ws = ProjectWorkspace(project: try store.create(name: "v"))
        let v = ws.documentVersion
        ws.text += "x"
        XCTAssertEqual(ws.documentVersion, v)
        ws.open("app.js")
        XCTAssertEqual(ws.documentVersion, v + 1)
    }

    func testAutosave() async throws {
        let project = try store.create(name: "auto")
        let ws = ProjectWorkspace(project: project)
        ws.autosaveDelay = .milliseconds(50)
        ws.text = "<p>auto</p>"
        XCTAssertTrue(ws.isDirty)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(ws.isDirty)
        XCTAssertEqual(ws.saveRevision, 1)
        XCTAssertEqual(try String(contentsOf: project.url.appendingPathComponent("index.html"), encoding: .utf8), "<p>auto</p>")
    }

    func testRenameMovesOpenFileAndFolders() throws {
        let ws = ProjectWorkspace(project: try store.create(name: "r"))
        ws.createFile("src/app2.js", contents: "1")
        XCTAssertEqual(ws.openFile, "src/app2.js")
        ws.rename("src", to: "lib")
        XCTAssertNil(ws.lastError)
        XCTAssertEqual(ws.openFile, "lib/app2.js")
        XCTAssertTrue(ws.files.contains("lib/app2.js"))
        ws.rename("lib/app2.js", to: "../out.js")
        XCTAssertNotNil(ws.lastError)
    }

    func testDeleteFolderClosesOpenFile() throws {
        let ws = ProjectWorkspace(project: try store.create(name: "d"))
        ws.createFile("src/x.js", contents: "x")
        ws.delete("src")
        XCTAssertNil(ws.openFile)
        XCTAssertFalse(ws.files.contains("src/x.js"))
        XCTAssertFalse(ws.directories.contains("src"))
    }

    func testWriteUpdatesOpenDocument() throws {
        let ws = ProjectWorkspace(project: try store.create(name: "w"))
        XCTAssertEqual(ws.openFile, "index.html")
        try ws.write("index.html", contents: "new")
        XCTAssertEqual(ws.text, "new")
        XCTAssertFalse(ws.isDirty)
        XCTAssertEqual(try ws.read("index.html"), "new")
        XCTAssertThrowsError(try ws.write("../x", contents: ""))
    }

    func testEditorBundleIsPresent() {
        XCTAssertNotNil(CodeEditorView.editorURL)
        let js = CodeEditorView.editorURL?.deletingLastPathComponent().appendingPathComponent("editor.js")
        XCTAssertTrue(FileManager.default.fileExists(atPath: js?.path ?? ""))
        // Prettier is a separate bundle, loaded on first "Format".
        let format = CodeEditorView.editorURL?.deletingLastPathComponent().appendingPathComponent("format.js")
        XCTAssertTrue(FileManager.default.fileExists(atPath: format?.path ?? ""))
    }

    func testWordCountIgnoresMarkdownMarkers() {
        XCTAssertEqual(ProjectWorkspace.wordCount(""), 0)
        XCTAssertEqual(ProjectWorkspace.wordCount("# Notes\n\n- [ ] Buy **milk** -- don't forget!"), 5)
        XCTAssertEqual(ProjectWorkspace.wordCount("one\ttwo\nthree   four"), 4)
        XCTAssertEqual(ProjectWorkspace.wordCount("Zażółć gęślą jaźń 2026"), 4)
        XCTAssertEqual(ProjectWorkspace.wordCount("--- * > ``` |"), 0)
    }

    func testNotesProjectOpensOnItsNotes() throws {
        let template = try XCTUnwrap(ProjectTemplate.all.first { $0.id == "notes" })
        let ws = ProjectWorkspace(project: try store.create(name: "n", template: template))
        XCTAssertEqual(ws.openFile, "notes.md")
        XCTAssertTrue(ws.files.contains("index.html"), "Run needs an entry point")
        // Other projects still open on index.html.
        XCTAssertEqual(ProjectWorkspace(project: try store.create(name: "h")).openFile, "index.html")
    }

    func testFormattableFiles() {
        for name in ["app.js", "index.html", "style.css", "data.json", "README.md", "main.py", "x.tsx"] {
            XCTAssertTrue(CodeEditorView.canFormat(name), name)
        }
        for name in ["notes.txt", "data.csv", "Makefile", "logo.png"] {
            XCTAssertFalse(CodeEditorView.canFormat(name), name)
        }
    }
}
