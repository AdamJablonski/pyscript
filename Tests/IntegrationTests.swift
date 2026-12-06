import XCTest
@testable import Cider

@MainActor
final class IntegrationTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("CiderIntegration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Python runtime routing

    func testRuntimeRouteAndFileNames() {
        XCTAssertEqual(ProjectSchemeHandler.runtimeFile(forPath: "/__cider/runtime/pyodide/pyodide.js"), "pyodide.js")
        XCTAssertNil(ProjectSchemeHandler.runtimeFile(forPath: "/index.html"))
        XCTAssertTrue(RuntimeStore.isValidFileName("pyodide.asm.wasm"))
        XCTAssertTrue(RuntimeStore.isValidFileName("numpy-2.4.6-cp314-cp314-pyodide_2025_0_wasm32.whl"))
        XCTAssertFalse(RuntimeStore.isValidFileName("../secret"))
        XCTAssertFalse(RuntimeStore.isValidFileName("a/b.js"))
        XCTAssertFalse(RuntimeStore.isValidFileName(".hidden"))
        XCTAssertFalse(RuntimeStore.isValidFileName(""))
    }

    func testPerProjectDataStoreIDIsStableAndDistinct() {
        let a = RunnerAPI.storeID(for: URL(fileURLWithPath: "/x/Projects/Alpha"))
        let a2 = RunnerAPI.storeID(for: URL(fileURLWithPath: "/y/Projects/Alpha"))
        let b = RunnerAPI.storeID(for: URL(fileURLWithPath: "/x/Projects/Beta"))
        XCTAssertEqual(a, a2)
        XCTAssertNotEqual(a, b)
    }

    /// Every documented `cider.*` function exists in a running page (not just in the script text).
    func testBridgeExposesAPIsAtRuntime() async throws {
        let missing = try await HeadlessRunner().runJavaScript("""
            const names = ["haptic", "python", "runPython", "pip", "files.read", "files.write", "files.list",
              "clipboard.read", "clipboard.write", "share", "notify", "location", "runShortcut",
              "shortcut.input", "shortcut.output"];
            const get = (path) => path.split(".").reduce((o, k) => (o == null ? undefined : o[k]), cider);
            return names.filter((n) => typeof get(n) !== "function").join(",") + "|" + cider.platform;
            """, input: nil)
        XCTAssertEqual(missing, "|ios")
    }

    /// cider.files reads and writes inside the project only.
    func testFilesAPIStaysInsideProject() async throws {
        let store = ProjectStore(root: folder, templatesRoot: nil)
        let project = try store.createEmpty(name: "Files")
        try """
        <!doctype html><script>
        (async () => {
          await cider.files.write("notes/a.txt", "hello");
          const read = await cider.files.read("notes/a.txt");
          const list = await cider.files.list();
          let escaped = "no";
          try { await cider.files.write("../outside.txt", "x"); escaped = "yes"; } catch (_) {}
          try { await cider.files.read("../../etc/hosts"); escaped = "yes"; } catch (_) {}
          cider.shortcut.output(JSON.stringify({ read, hasFile: list.includes("notes/a.txt"), escaped }));
        })();
        </script>
        """.write(to: project.url.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        let output = try await HeadlessRunner().runProject(at: project.url, input: nil, timeout: .seconds(10))
        XCTAssertEqual(output, #"{"read":"hello","hasFile":true,"escaped":"no"}"#)
        XCTAssertEqual(try String(contentsOf: project.url.appendingPathComponent("notes/a.txt"), encoding: .utf8), "hello")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("outside.txt").path))
    }

    // MARK: Export

    func testPreparePWAAddsManifestWorkerAndTags() throws {
        try "<!doctype html><html><head><title>T</title></head><body></body></html>"
            .write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "body{}".write(to: folder.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)

        try ExportService.preparePWA(in: folder, name: "My App")

        let fm = FileManager.default
        for file in ["manifest.webmanifest", "sw.js", "icon.svg", "cider-web.js"] {
            XCTAssertTrue(fm.fileExists(atPath: folder.appendingPathComponent(file).path), file)
        }
        let html = try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertTrue(html.contains("manifest.webmanifest"))
        XCTAssertEqual(html.components(separatedBy: "cider-web.js").count, 2)
        let sw = try String(contentsOf: folder.appendingPathComponent("sw.js"), encoding: .utf8)
        XCTAssertTrue(sw.contains("\"style.css\""))
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("manifest.webmanifest"))) as? [String: Any]
        XCTAssertEqual(manifest?["name"] as? String, "My App")

        // Running it twice does not inject the tags twice.
        try ExportService.preparePWA(in: folder, name: "My App")
        let again = try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8)
        XCTAssertEqual(again.components(separatedBy: "cider-web.js").count, 2)
    }

    func testPreparePWARequiresIndex() {
        XCTAssertThrowsError(try ExportService.preparePWA(in: folder, name: "Empty"))
    }

    // MARK: Shortcuts

    func testShortcutsRunURL() throws {
        let url = try XCTUnwrap(ShortcutsBridge.runURL(name: "Make GIF", input: "a&b", id: "42"))
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(url.scheme, "shortcuts")
        XCTAssertEqual(value("name"), "Make GIF")
        XCTAssertEqual(value("input"), "text")
        XCTAssertEqual(value("text"), "a&b")
        XCTAssertEqual(value("x-success"), "cider://x-callback/success?id=42")
    }

    func testPythonPreludeQuotesInput() {
        XCTAssertEqual(RunPythonIntent.prelude(input: nil), "input_text = \"\"\n")
        XCTAssertEqual(RunPythonIntent.prelude(input: "a\"b\nc/d"), "input_text = \"a\\\"b\\nc/d\"\n")
    }

    func testRouterOpensProjectFromURL() throws {
        let store = ProjectStore(root: folder, templatesRoot: nil)
        _ = try store.createEmpty(name: "Demo")
        let router = AppRouter()
        router.handle(url: URL(string: "cider://run?project=Demo")!, store: store)
        XCTAssertEqual(router.path.last?.name, "Demo")
        XCTAssertEqual(router.runOnOpen, "Demo")
    }

    // MARK: Headless runner

    func testHeadlessJavaScriptReturnsValueAndInput() async throws {
        let value = try await HeadlessRunner().runJavaScript(
            "const i = await cider.shortcut.input(); return i.toUpperCase() + (1 + 2);", input: "hi")
        XCTAssertEqual(value, "HI3")
    }

    func testHeadlessJavaScriptReportsErrors() async {
        do {
            _ = try await HeadlessRunner().runJavaScript("throw new Error('boom')", input: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("boom"), error.localizedDescription)
        }
    }

    func testHeadlessProjectOutput() async throws {
        let store = ProjectStore(root: folder, templatesRoot: nil)
        let project = try store.createEmpty(name: "Echo")
        try """
        <!doctype html><script>
        cider.shortcut.input().then((i) => cider.shortcut.output("echo:" + i));
        </script>
        """.write(to: project.url.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        let output = try await HeadlessRunner().runProject(at: project.url, input: "x", timeout: .seconds(10))
        XCTAssertEqual(output, "echo:x")
    }
}
