import Foundation

/// Editing state for one open project: its files, the open file and its unsaved text.
@MainActor
final class ProjectWorkspace: ObservableObject {
    let project: Project

    @Published private(set) var files: [String] = []
    @Published private(set) var openFile: String?
    @Published var text: String = "" {
        didSet { if text != savedText { isDirty = true } }
    }
    @Published private(set) var isDirty = false
    @Published var lastError: String?

    private var savedText = ""
    private let fm = FileManager.default

    static let textExtensions: Set<String> = [
        "html", "htm", "css", "js", "mjs", "json", "txt", "md", "py", "svg", "xml", "csv", "webmanifest",
    ]

    init(project: Project) {
        self.project = project
        reloadFiles()
        if let first = files.first(where: { $0 == "index.html" }) ?? files.first {
            open(first)
        }
    }

    func reloadFiles() {
        let root = project.url.resolvingSymlinksInPath()
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var result: [String] = []
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                 options: [.skipsHiddenFiles]) {
            for case let url as URL in e {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let path = url.resolvingSymlinksInPath().path
                if path.hasPrefix(rootPath) { result.append(String(path.dropFirst(rootPath.count))) }
            }
        }
        files = result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func isEditable(_ path: String) -> Bool {
        textExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    func open(_ path: String) {
        do {
            try saveIfNeeded()
            let url = try ProjectPaths.resolve(path, in: project.url)
            let content = try Self.isEditable(path)
                ? String(contentsOf: url, encoding: .utf8)
                : "// Binary file — not editable."
            savedText = content
            text = content
            isDirty = false
            openFile = path
        } catch {
            lastError = error.localizedDescription
        }
    }

    func saveIfNeeded() throws {
        guard isDirty, let openFile, Self.isEditable(openFile) else { return }
        let url = try ProjectPaths.resolve(openFile, in: project.url)
        try text.write(to: url, atomically: true, encoding: .utf8)
        savedText = text
        isDirty = false
    }

    func save() {
        do { try saveIfNeeded() } catch { lastError = error.localizedDescription }
    }

    func createFile(_ path: String, contents: String = "") {
        do {
            let normalized = try ProjectPaths.normalize(path)
            let url = try ProjectPaths.resolve(normalized, in: project.url)
            guard !fm.fileExists(atPath: url.path) else {
                lastError = "\"\(normalized)\" already exists."
                return
            }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
            reloadFiles()
            open(normalized)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func deleteFile(_ path: String) {
        do {
            let url = try ProjectPaths.resolve(path, in: project.url)
            try fm.removeItem(at: url)
            if openFile == path {
                openFile = nil
                savedText = ""
                text = ""
                isDirty = false
            }
            reloadFiles()
        } catch {
            lastError = error.localizedDescription
        }
    }
}
