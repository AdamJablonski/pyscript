import Foundation

/// The parts of Pyodide's `pyodide-lock.json` that Cider needs: package files, their
/// dependencies and checksums.
struct PyodideLock: Sendable {
    struct Package: Sendable, Equatable {
        let name: String
        let fileName: String
        let sha256: String
        let depends: [String]
        let imports: [String]
    }

    let packages: [String: Package]
    /// file name → package, for checksum verification
    let byFile: [String: Package]

    init(data: Data) throws {
        struct Raw: Decodable {
            struct Entry: Decodable {
                let name: String
                let file_name: String
                let sha256: String?
                let depends: [String]?
                let imports: [String]?
            }
            let packages: [String: Entry]
        }
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        var packages: [String: Package] = [:]
        for (key, entry) in raw.packages {
            packages[Self.normalize(key)] = Package(name: entry.name, fileName: entry.file_name,
                                                    sha256: entry.sha256 ?? "", depends: entry.depends ?? [],
                                                    imports: entry.imports ?? [])
        }
        self.packages = packages
        byFile = Dictionary(packages.values.map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// PEP 503 normalisation: "Python_Dateutil" → "python-dateutil".
    static func normalize(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: ".", with: "-")
    }

    /// The packages and all their dependencies, dependencies first. Unknown names are returned in `missing`.
    func resolve(_ names: [String]) -> (packages: [Package], missing: [String]) {
        var ordered: [Package] = []
        var seen: Set<String> = []
        var missing: [String] = []
        func visit(_ name: String) {
            let key = Self.normalize(name)
            guard !seen.contains(key) else { return }
            seen.insert(key)
            guard let package = packages[key] else {
                missing.append(name)
                return
            }
            for dependency in package.depends { visit(dependency) }
            ordered.append(package)
        }
        names.forEach(visit)
        return (ordered, missing)
    }
}
