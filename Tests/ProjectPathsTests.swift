import XCTest
@testable import Cider

final class ProjectPathsTests: XCTestCase {
    let root = URL(fileURLWithPath: "/tmp/project", isDirectory: true)

    func testResolvesSimpleAndNestedPaths() throws {
        XCTAssertEqual(try ProjectPaths.resolve("index.html", in: root).path, "/tmp/project/index.html")
        XCTAssertEqual(try ProjectPaths.resolve("src/app.js", in: root).path, "/tmp/project/src/app.js")
        XCTAssertEqual(try ProjectPaths.resolve("/index.html", in: root).path, "/tmp/project/index.html")
    }

    func testRejectsTraversalAndEmptyComponents() {
        for bad in ["", "/", "..", "../secret", "a/../../b", "./a", "a//b", "a/", "a\\b"] {
            XCTAssertThrowsError(try ProjectPaths.resolve(bad, in: root), "expected \(bad) to be rejected")
        }
    }

    func testNormalize() throws {
        XCTAssertEqual(try ProjectPaths.normalize("//src/app.js"), "src/app.js")
    }
}
