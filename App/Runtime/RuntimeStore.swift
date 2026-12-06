import CryptoKit
import Foundation

/// Caches downloadable runtimes (Pyodide) in Application Support and serves them to running apps
/// at `cider://app/__cider/runtime/pyodide/<file>` (same origin as the app, so ES module imports
/// and WebAssembly streaming work without CORS).
///
/// Files are fetched from the official CDN on first use and kept for offline use.
actor RuntimeStore {
    static let shared = RuntimeStore()

    static let pyodideVersion = "314.0.8"
    static let pyodideCDN = URL(string: "https://cdn.jsdelivr.net/pyodide/v\(pyodideVersion)/full/")!
    static let routePrefix = "__cider/runtime/pyodide/"
    /// Files needed to start Python without network.
    static let pyodideCore = ["pyodide.js", "pyodide.mjs", "pyodide.asm.mjs", "pyodide.asm.wasm",
                              "python_stdlib.zip", "pyodide-lock.json"]

    /// Packages offered for offline use in Settings → Python (sizes include dependencies).
    static let offlinePackages: [(name: String, title: String, approxMB: Int)] = [
        ("numpy", "numpy", 3),
        ("pandas", "pandas", 8),
        ("matplotlib", "matplotlib", 13),
        ("micropip", "micropip (for requirements.txt and PyPI packages)", 1),
    ]

    let root: URL
    /// Downloads go through this session (replaced in tests).
    let session: URLSession
    private var inFlight: [String: Task<Data, Error>] = [:]
    private var lockCache: PyodideLock?

    struct ChecksumError: LocalizedError {
        let file: String
        var errorDescription: String? { "\(file) did not match its published checksum and was not saved." }
    }

    init(root: URL? = nil, session: URLSession = .shared) {
        self.session = session
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Runtimes/pyodide-\(Self.pyodideVersion)", isDirectory: true)
        self.root = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = base
        try? mutable.setResourceValues(values)
    }

    /// Validates a runtime file name (flat names only, e.g. "numpy-2.4.6-cp314-….whl").
    static func isValidFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count < 200, !name.hasPrefix(".") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-+"))
        return name.unicodeScalars.allSatisfy(allowed.contains)
    }

    nonisolated func cachedURL(for file: String) -> URL { root.appendingPathComponent(file) }

    nonisolated func isCached(_ file: String) -> Bool {
        FileManager.default.fileExists(atPath: cachedURL(for: file).path)
    }

    nonisolated var isCoreAvailable: Bool { Self.pyodideCore.allSatisfy(isCached) }

    /// Returns the file, downloading and caching it if needed.
    func data(for file: String) async throws -> Data {
        guard Self.isValidFileName(file) else { throw URLError(.badURL) }
        let local = cachedURL(for: file)
        if let data = try? Data(contentsOf: local) { return data }
        // Package files are listed in the lock file with a SHA-256; verify them before caching.
        let expected = file == "pyodide-lock.json" ? nil : (try? await lock())?.byFile[file]?.sha256
        // (checked after the await above, so concurrent requests share one download)
        if let task = inFlight[file] { return try await task.value }
        let task = Task<Data, Error> {
            let (data, response) = try await session.data(from: Self.pyodideCDN.appendingPathComponent(file))
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.fileDoesNotExist)
            }
            if let expected, !expected.isEmpty, Self.sha256Hex(data) != expected.lowercased() {
                throw ChecksumError(file: file)
            }
            try data.write(to: local, options: .atomic)
            return data
        }
        inFlight[file] = task
        defer { inFlight[file] = nil }
        return try await task.value
    }

    /// Downloads the core runtime for offline use.
    func prefetchCore(progress: @Sendable (Double) -> Void) async throws {
        for (i, file) in Self.pyodideCore.enumerated() {
            _ = try await data(for: file)
            progress(Double(i + 1) / Double(Self.pyodideCore.count))
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Pyodide's package index (downloaded with the core runtime).
    func lock() async throws -> PyodideLock {
        if let lockCache { return lockCache }
        let lock = try PyodideLock(data: try await data(for: "pyodide-lock.json"))
        lockCache = lock
        return lock
    }

    /// The lock file if it is already cached (no network).
    nonisolated func cachedLock() -> PyodideLock? {
        guard let data = try? Data(contentsOf: cachedURL(for: "pyodide-lock.json")) else { return nil }
        return try? PyodideLock(data: data)
    }

    /// True when the package and its dependencies are cached.
    nonisolated func isPackageAvailable(_ name: String) -> Bool {
        guard let lock = cachedLock() else { return false }
        let resolved = lock.resolve([name])
        return resolved.missing.isEmpty && resolved.packages.allSatisfy { isCached($0.fileName) }
    }

    /// Downloads packages and their dependencies (and the core runtime) for offline use.
    func prefetchPackages(_ names: [String], progress: @Sendable (Double) -> Void) async throws {
        try await prefetchCore { progress($0 * 0.3) }
        let resolved = try await lock().resolve(names)
        if let unknown = resolved.missing.first {
            throw URLError(.fileDoesNotExist, userInfo: [NSLocalizedDescriptionKey: "Pyodide has no package named \(unknown)."])
        }
        for (i, package) in resolved.packages.enumerated() {
            _ = try await data(for: package.fileName)
            progress(0.3 + 0.7 * Double(i + 1) / Double(resolved.packages.count))
        }
    }

    /// Removes cached package files, keeping the core runtime.
    func removePackages() throws {
        let fm = FileManager.default
        for item in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where !Self.pyodideCore.contains(item.lastPathComponent) {
            try fm.removeItem(at: item)
        }
    }

    func clear() throws {
        let fm = FileManager.default
        for item in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try fm.removeItem(at: item)
        }
        lockCache = nil
    }

    nonisolated func cachedSizeBytes() -> Int64 {
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
