import XCTest
@testable import Cider

@MainActor
final class RuntimeTests: XCTestCase {
    func testMIMETypes() {
        XCTAssertEqual(MIME.type(forExtension: "html"), "text/html; charset=utf-8")
        XCTAssertEqual(MIME.type(forExtension: "JS"), "text/javascript; charset=utf-8")
        XCTAssertEqual(MIME.type(forExtension: "wasm"), "application/wasm")
        XCTAssertEqual(MIME.type(forExtension: "unknown"), "application/octet-stream")
    }

    func testSchemeHandlerServesFilesAndBlocksTraversal() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CiderScheme-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "<h1>hi</h1>".write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "sub".write(to: root.appendingPathComponent("sub/index.html"), atomically: true, encoding: .utf8)

        let index = ProjectSchemeHandler.response(forPath: "/index.html", in: root)
        XCTAssertEqual(index.statusCode, 200)
        XCTAssertEqual(index.contentType, "text/html; charset=utf-8")
        XCTAssertEqual(String(decoding: index.body, as: UTF8.self), "<h1>hi</h1>")

        XCTAssertEqual(ProjectSchemeHandler.response(forPath: "/", in: root).statusCode, 200)
        XCTAssertEqual(String(decoding: ProjectSchemeHandler.response(forPath: "/sub", in: root).body, as: UTF8.self), "sub")
        XCTAssertEqual(ProjectSchemeHandler.response(forPath: "/missing.js", in: root).statusCode, 404)
        XCTAssertEqual(ProjectSchemeHandler.response(forPath: "/../etc/passwd", in: root).statusCode, 404)

        // Paths as the scheme handler receives them from real URLs, including encoded dots and slashes.
        try "secret".write(to: root.deletingLastPathComponent().appendingPathComponent("cider-secret-\(root.lastPathComponent)"),
                           atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent().appendingPathComponent("cider-secret-\(root.lastPathComponent)")) }
        for raw in ["cider://app/%2e%2e/cider-secret-\(root.lastPathComponent)",
                    "cider://app/sub/%2E%2E/%2E%2E/cider-secret-\(root.lastPathComponent)",
                    "cider://app/..%2fcider-secret-\(root.lastPathComponent)"] {
            let path = try XCTUnwrap(URL(string: raw)).path
            let response = ProjectSchemeHandler.response(forPath: path, in: root)
            XCTAssertNotEqual(String(decoding: response.body, as: UTF8.self), "secret", raw)
            XCTAssertEqual(response.statusCode, 404, raw)
        }
    }

    func testRunSessionHandlesBridgeMessages() {
        let session = RunSession()
        session.handle(message: ["type": "console", "level": "warn", "message": "careful"] as [String: Any])
        session.handle(message: ["type": "error", "message": "boom", "source": "cider://app/app.js",
                                 "line": NSNumber(value: 3), "column": NSNumber(value: 7)] as [String: Any])
        session.handle(message: ["type": "unknown"])
        session.handle(message: "not a dict")

        XCTAssertEqual(session.entries.count, 2)
        XCTAssertEqual(session.entries[0].level, .warn)
        XCTAssertEqual(session.errors.first?.message, "boom")
        XCTAssertEqual(session.errors.first?.location, "app.js:3:7")

        let before = session.runID
        session.restart()
        XCTAssertNotEqual(session.runID, before)
        XCTAssertTrue(session.entries.isEmpty)
    }
}
