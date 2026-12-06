import XCTest
@testable import Cider

@MainActor
final class GitFSHandlerTests: XCTestCase {
    var root: URL!
    var fs: GitFSHandler!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderGitFS-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        fs = GitFSHandler(root: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testPathMapping() throws {
        XCTAssertEqual(try fs.url(for: "/").path, root.path)
        XCTAssertEqual(try fs.url(for: ".").path, root.path)
        XCTAssertEqual(try fs.url(for: "/.git/HEAD").lastPathComponent, "HEAD")
        XCTAssertThrowsError(try fs.url(for: "/../outside"))
    }

    func testFileOperationsAndErrorCodes() throws {
        XCTAssertThrowsError(try fs.perform("readFile", ["path": "/nope"])) { e in
            XCTAssertEqual((e as? GitFSHandler.FSError)?.code, "ENOENT")
        }
        _ = try fs.perform("mkdir", ["path": "/.git"])
        XCTAssertThrowsError(try fs.perform("mkdir", ["path": "/.git"])) { e in
            XCTAssertEqual((e as? GitFSHandler.FSError)?.code, "EEXIST")
        }
        XCTAssertThrowsError(try fs.perform("writeFile", ["path": "/missing/dir/file", "data": ""])) { e in
            XCTAssertEqual((e as? GitFSHandler.FSError)?.code, "ENOENT")
        }
        _ = try fs.perform("writeFile", ["path": "/.git/HEAD", "data": Data("ref: main\n".utf8).base64EncodedString()])
        let read = try fs.perform("readFile", ["path": "/.git/HEAD"])
        XCTAssertEqual(Data(base64Encoded: read["data"] as! String), Data("ref: main\n".utf8))
        let stat = try fs.perform("stat", ["path": "/.git/HEAD"])
        XCTAssertEqual(stat["type"] as? String, "file")
        XCTAssertEqual(stat["size"] as? Int, 10)
        XCTAssertEqual((try fs.perform("stat", ["path": "/"]))["type"] as? String, "dir")
        XCTAssertEqual(try fs.perform("readdir", ["path": "/.git"])["entries"] as? [String], ["HEAD"])
        XCTAssertThrowsError(try fs.perform("rmdir", ["path": "/.git"])) { e in
            XCTAssertEqual((e as? GitFSHandler.FSError)?.code, "ENOTEMPTY")
        }
        // A symlink in a cloned repository becomes a small file, never a real link that could
        // point outside the project.
        _ = try fs.perform("symlink", ["path": "/link", "target": "/etc/hosts"])
        let attrs = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("link").path)
        XCTAssertEqual(attrs[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("link"), encoding: .utf8), "/etc/hosts")
        XCTAssertThrowsError(try fs.perform("writeFile", ["path": "/../escape", "data": ""]))
        _ = try fs.perform("unlink", ["path": "/link"])
        _ = try fs.perform("unlink", ["path": "/.git/HEAD"])
        _ = try fs.perform("rmdir", ["path": "/.git"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path))
    }
}

@MainActor
final class GitServiceTests: XCTestCase {
    func testInitCommitStatusLogAndDiff() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderGit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let project = try store.create(name: "repo")
        let git = GitService(root: project.url)

        let notRepo = await git.isRepo()
        XCTAssertFalse(notRepo)
        try await git.initRepo()
        let isRepo = await git.isRepo()
        XCTAssertTrue(isRepo)

        let initial = try await git.status()
        XCTAssertEqual(Set(initial.map(\.path)), ["index.html", "style.css", "app.js"])
        XCTAssertTrue(initial.allSatisfy { $0.status == "untracked" })

        let oid = try await git.commitAll(message: "Initial commit")
        XCTAssertEqual(oid.count, 40)
        let clean = try await git.status()
        XCTAssertTrue(clean.isEmpty)

        // Make sure the modification time differs from the commit's.
        try await Task.sleep(for: .milliseconds(1100))
        try "changed".write(to: project.url.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
        let changed = try await git.status()
        XCTAssertEqual(changed, [GitStatusEntry(path: "app.js", status: "modified")])
        let head = try await git.readHead("app.js")
        XCTAssertTrue(head?.contains("let taps = 0;") == true)

        try await git.commitAll(message: "Change app")
        let log = try await git.log()
        XCTAssertEqual(log.map { $0.message.trimmingCharacters(in: .whitespacesAndNewlines) }, ["Change app", "Initial commit"])
        let info = try await git.info()
        XCTAssertEqual(info.branch, "main")
    }

    func testErrorsAreReadable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderGitErr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let git = GitService(root: root)
        try await git.initRepo()
        do {
            try await git.checkout("does-not-exist")
            XCTFail("expected an error")
        } catch let error as GitError {
            XCTAssertFalse(error.message.isEmpty)
        }
    }

    func testSuggestedName() {
        XCTAssertEqual(ProjectStore.suggestedName(forRepoURL: "https://github.com/me/my-app.git"), "my-app")
        XCTAssertEqual(ProjectStore.suggestedName(forRepoURL: "https://github.com/me/tool/"), "tool")
    }
}
