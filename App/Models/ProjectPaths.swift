import Foundation

enum ProjectPathError: LocalizedError, Equatable {
    case empty
    case invalidComponent(String)

    var errorDescription: String? {
        switch self {
        case .empty: return "The path is empty."
        case .invalidComponent(let c): return "The path contains an invalid component: \"\(c)\"."
        }
    }
}

/// The single place that turns user-, web- or model-supplied relative paths into file URLs.
/// Anything that could escape the project folder is rejected.
enum ProjectPaths {
    /// Splits and validates a relative path such as `"src/app.js"` or `"/index.html"`.
    /// A leading slash is tolerated (URL paths have one); `.`/`..`/empty components are not.
    static func components(of relativePath: String) throws -> [String] {
        var path = relativePath
        while path.hasPrefix("/") { path.removeFirst() }
        guard !path.isEmpty else { throw ProjectPathError.empty }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." || part.contains("\0") || part.contains("\\") {
                throw ProjectPathError.invalidComponent(part)
            }
        }
        return parts
    }

    static func resolve(_ relativePath: String, in root: URL) throws -> URL {
        let parts = try components(of: relativePath)
        var url = root
        for (i, part) in parts.enumerated() {
            url.appendPathComponent(part, isDirectory: i < parts.count - 1)
        }
        return url
    }

    /// Normalised relative path ("a/b.js") for display and storage.
    static func normalize(_ relativePath: String) throws -> String {
        try components(of: relativePath).joined(separator: "/")
    }
}
