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
