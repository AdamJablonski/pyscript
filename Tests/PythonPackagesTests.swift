import XCTest
@testable import Cider

final class PythonPackagesTests: XCTestCase {
    private let lockJSON = """
    {"info": {"version": "314.0.8"}, "packages": {
      "numpy": {"name": "numpy", "file_name": "numpy-2.4.6-cp314-cp314-pyemscripten_2026_0_wasm32.whl",
                "sha256": "abc", "depends": [], "imports": ["numpy"]},
      "pandas": {"name": "pandas", "file_name": "pandas-3.0.2.whl", "sha256": "def",
                 "depends": ["numpy", "python-dateutil", "pytz"], "imports": ["pandas"]},
      "python-dateutil": {"name": "python-dateutil", "file_name": "python_dateutil-2.9.0.whl", "sha256": "",
                          "depends": ["six"], "imports": ["dateutil"]},
      "six": {"name": "six", "file_name": "six-1.17.0.whl", "sha256": "", "depends": [], "imports": ["six"]},
      "pytz": {"name": "pytz", "file_name": "pytz-2026.1.whl", "sha256": "", "depends": [], "imports": ["pytz"]}
    }}
    """

    func testResolveIncludesDependenciesFirstOnce() throws {
        let lock = try PyodideLock(data: Data(lockJSON.utf8))
        let result = lock.resolve(["pandas", "numpy", "NumPy", "nope"])
        let names = result.packages.map(\.name)
        XCTAssertEqual(Set(names), ["numpy", "six", "python-dateutil", "pytz", "pandas"])
        XCTAssertEqual(names.count, 5)
        XCTAssertLessThan(names.firstIndex(of: "six")!, names.firstIndex(of: "python-dateutil")!)
        XCTAssertEqual(names.last, "pandas")
        XCTAssertEqual(result.missing, ["nope"])
    }

    func testNormalizationAndFileLookup() throws {
        let lock = try PyodideLock(data: Data(lockJSON.utf8))
        XCTAssertEqual(PyodideLock.normalize("Python_Dateutil"), "python-dateutil")
        XCTAssertEqual(lock.resolve(["python_dateutil"]).packages.last?.name, "python-dateutil")
        XCTAssertEqual(lock.byFile["pandas-3.0.2.whl"]?.sha256, "def")
    }

    func testSHA256Hex() {
        XCTAssertEqual(RuntimeStore.sha256Hex(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testOfflinePackageAvailabilityUsesCachedFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderRuntime-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RuntimeStore(root: root)
        XCTAssertFalse(store.isPackageAvailable("numpy"))
        try Data(lockJSON.utf8).write(to: store.cachedURL(for: "pyodide-lock.json"))
        XCTAssertFalse(store.isPackageAvailable("numpy"))
        try Data().write(to: store.cachedURL(for: "numpy-2.4.6-cp314-cp314-pyemscripten_2026_0_wasm32.whl"))
        XCTAssertTrue(store.isPackageAvailable("numpy"))
        XCTAssertFalse(store.isPackageAvailable("pandas"))
        try await store.removePackages()
        XCTAssertFalse(store.isPackageAvailable("numpy"))
        XCTAssertTrue(store.isCached("pyodide-lock.json"))
    }

    /// A package whose download doesn't match the lock file's SHA-256 is rejected and not cached;
    /// a matching one is cached and then served without downloading again.
    func testDownloadsAreCheckedAgainstTheLockFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderChecksum-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let wheel = "numpy-2.4.6-cp314-cp314-pyemscripten_2026_0_wasm32.whl"
        let good = "real wheel bytes"
        let lock = lockJSON.replacingOccurrences(of: #""sha256": "abc""#,
                                                 with: "\"sha256\": \"\(RuntimeStore.sha256Hex(Data(good.utf8)))\"")
        let store = RuntimeStore(root: root, session: StubURLProtocol.session())
        try Data(lock.utf8).write(to: store.cachedURL(for: "pyodide-lock.json"))
        StubURLProtocol.requests = []

        StubURLProtocol.replies = [(200, "tampered bytes")]
        do {
            _ = try await store.data(for: wheel)
            XCTFail("a download with the wrong checksum was accepted")
        } catch {
            XCTAssertTrue(error is RuntimeStore.ChecksumError, "\(error)")
        }
        XCTAssertFalse(store.isCached(wheel), "a rejected download must not be cached")
        XCTAssertEqual(StubURLProtocol.requests.first?.url, RuntimeStore.pyodideCDN.appendingPathComponent(wheel))

        StubURLProtocol.replies = [(200, good)]
        let data = try await store.data(for: wheel)
        XCTAssertEqual(data, Data(good.utf8))
        XCTAssertTrue(store.isCached(wheel))

        // Served from the cache now: no further request.
        StubURLProtocol.replies = []
        let count = StubURLProtocol.requests.count
        let again = try await store.data(for: wheel)
        XCTAssertEqual(again, Data(good.utf8))
        XCTAssertEqual(StubURLProtocol.requests.count, count)
    }

    func testFailedDownloadIsNotCached() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderDL-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RuntimeStore(root: root, session: StubURLProtocol.session())
        try Data(lockJSON.utf8).write(to: store.cachedURL(for: "pyodide-lock.json"))
        StubURLProtocol.replies = [(404, "Not found")]
        do {
            _ = try await store.data(for: "six-1.17.0.whl")
            XCTFail("expected an error")
        } catch {}
        XCTAssertFalse(store.isCached("six-1.17.0.whl"))
        // Unsafe names never reach the network.
        StubURLProtocol.requests = []
        do {
            _ = try await store.data(for: "../Documents/secret")
            XCTFail("expected an error")
        } catch {}
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }
}

@MainActor
final class TemplateTests: XCTestCase {
    func testEveryTemplateIsBundledAndCreatable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CiderTemplates-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        for template in ProjectTemplate.all {
            let project = try store.create(name: "T \(template.id)", template: template)
            XCTAssertTrue(FileManager.default.fileExists(atPath: project.url.appendingPathComponent("index.html").path),
                          "\(template.id) has no index.html")
            XCTAssertFalse(template.summary.isEmpty)
        }
    }

    func testShortcutsTemplateChoicesMatchTemplates() {
        XCTAssertEqual(Set(TemplateChoice.allCases.map(\.rawValue)), Set(ProjectTemplate.all.map(\.id)))
    }
}
