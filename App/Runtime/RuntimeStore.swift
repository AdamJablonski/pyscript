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

    let root: URL
    private var inFlight: [String: Task<Data, Error>] = [:]

    init(root: URL? = nil) {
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
        if let task = inFlight[file] { return try await task.value }
        let task = Task<Data, Error> {
            let (data, response) = try await URLSession.shared.data(from: Self.pyodideCDN.appendingPathComponent(file))
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.fileDoesNotExist)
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

    func clear() throws {
        let fm = FileManager.default
        for item in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try fm.removeItem(at: item)
        }
    }

    nonisolated func cachedSizeBytes() -> Int64 {
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
