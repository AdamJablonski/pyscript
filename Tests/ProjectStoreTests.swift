import XCTest
@testable import Cider

@MainActor
final class ProjectStoreTests: XCTestCase {
    var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CiderTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testTemplatesAreBundled() {
        let templates = Bundle.main.url(forResource: "Templates", withExtension: nil)
        XCTAssertNotNil(templates)
        let index = templates?.appendingPathComponent("html-app/index.html")
        XCTAssertTrue(FileManager.default.fileExists(atPath: index?.path ?? ""))
    }

    func testBridgeScriptIsBundled() {
        XCTAssertFalse(RunnerWebView.bridgeScript.isEmpty)
        XCTAssertTrue(RunnerWebView.bridgeScript.contains("handlers.cider.postMessage"))
    }

    func testCreateListAndDelete() throws {
        let store = ProjectStore(root: root)
        XCTAssertTrue(store.projects.isEmpty)

        let project = try store.create(name: "Hello App")
        XCTAssertEqual(store.projects.map(\.name), ["Hello App"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.url.appendingPathComponent("index.html").path))

        XCTAssertThrowsError(try store.create(name: "Hello App")) { error in
            XCTAssertEqual(error as? ProjectStoreError, .alreadyExists("Hello App"))
        }

        try store.delete(project)
        XCTAssertTrue(store.projects.isEmpty)
    }

    func testNameValidation() {
        XCTAssertTrue(ProjectStore.isValidName("my-app_2.0"))
        XCTAssertFalse(ProjectStore.isValidName(""))
        XCTAssertFalse(ProjectStore.isValidName("   "))
        XCTAssertFalse(ProjectStore.isValidName(".hidden"))
        XCTAssertFalse(ProjectStore.isValidName("a/b"))
        XCTAssertFalse(ProjectStore.isValidName(String(repeating: "x", count: 65)))
    }

    func testWorkspaceEditSaveAndCreateFile() throws {
        let store = ProjectStore(root: root)
        let project = try store.create(name: "ws")
        let workspace = ProjectWorkspace(project: project)

        XCTAssertEqual(workspace.openFile, "index.html")
        XCTAssertEqual(Set(workspace.files), ["index.html", "style.css", "app.js"])
        XCTAssertFalse(workspace.isDirty)

        workspace.text = "<p>changed</p>"
        XCTAssertTrue(workspace.isDirty)
        workspace.save()
        XCTAssertFalse(workspace.isDirty)
        let saved = try String(contentsOf: project.url.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertEqual(saved, "<p>changed</p>")

        workspace.createFile("lib/util.js", contents: "export const x = 1;")
        XCTAssertNil(workspace.lastError)
        XCTAssertEqual(workspace.openFile, "lib/util.js")
        XCTAssertTrue(workspace.files.contains("lib/util.js"))

        workspace.createFile("../escape.js")
        XCTAssertNotNil(workspace.lastError)
    }
}
