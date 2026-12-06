import Foundation

/// Editing state for one open project: its files, the open file and its unsaved text.
@MainActor
final class ProjectWorkspace: ObservableObject {
    let project: Project

    @Published private(set) var files: [String] = []
    @Published private(set) var directories: [String] = []
    @Published private(set) var openFile: String?
    /// Increments whenever a different document is loaded into the editor (not on edits).
    @Published private(set) var documentVersion = 0
    @Published var text: String = "" {
        didSet {
            guard text != savedText else { return }
            isDirty = true
            scheduleAutosave()
        }
    }
    @Published private(set) var isDirty = false
    /// Increments after every successful save; used for live preview.
    @Published private(set) var saveRevision = 0
    /// A line the editor should jump to (set when an error location is tapped).
    @Published var jumpRequest: JumpRequest?
    /// Set to ask the editor to format the open file (Prettier; Python is tidied).
    @Published var formatRequest: UUID?
    @Published var lastError: String?

    struct JumpRequest: Equatable {
        let id = UUID()
        let line: Int
    }

    var autosaveDelay: Duration = .seconds(1)

    private var savedText = ""
    private var autosaveTask: Task<Void, Never>?
    private let fm = FileManager.default

    nonisolated static let textExtensions: Set<String> = [
        "html", "htm", "css", "js", "mjs", "cjs", "jsx", "ts", "tsx", "json", "txt", "md", "py",
        "svg", "xml", "csv", "webmanifest", "yml", "yaml", "toml", "gitignore",
    ]

    init(project: Project) {
        self.project = project
        reloadFiles()
        // A notes project opens on its notes, other projects on their entry point.
        if let first = files.first(where: { $0 == "notes.md" })
            ?? files.first(where: { $0 == "index.html" })
            ?? files.first(where: { $0 == "main.py" })
            ?? files.first(where: Self.isEditable) {
            open(first)
        }
    }

    /// Words in `text` for the focus-mode counter: runs of letters or digits, so Markdown
    /// markers such as "#", "-" or "**" are not counted.
    nonisolated static func wordCount(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                if !inWord { count += 1 }
                inWord = true
            } else if inWord && (scalar == "'" || scalar == "’") {
                continue   // "don't" is one word
            } else {
                inWord = false
            }
        }
        return count
    }

    // MARK: Listing

    func reloadFiles() {
        let root = project.url.resolvingSymlinksInPath()
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        var fileList: [String] = []
        var dirList: [String] = []
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                 options: [.skipsHiddenFiles]) {
            for case let url as URL in e {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                let path = url.resolvingSymlinksInPath().path
                guard path.hasPrefix(rootPath) else { continue }
                let relative = String(path.dropFirst(rootPath.count))
                if values?.isDirectory == true {
                    dirList.append(relative)
                } else if values?.isRegularFile == true {
                    fileList.append(relative)
                }
            }
        }
        let order: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
        files = fileList.sorted(by: order)
        directories = dirList.sorted(by: order)
    }

    nonisolated static func isEditable(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name.hasPrefix(".") { return textExtensions.contains(String(name.dropFirst())) }
        return textExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    // MARK: Documents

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
            documentVersion += 1
        } catch {
            lastError = error.localizedDescription
        }
    }

    func saveIfNeeded() throws {
        autosaveTask?.cancel()
        autosaveTask = nil
        guard isDirty, let openFile, Self.isEditable(openFile) else { return }
        let url = try ProjectPaths.resolve(openFile, in: project.url)
        try text.write(to: url, atomically: true, encoding: .utf8)
        savedText = text
        isDirty = false
        saveRevision += 1
    }

    func save() {
        do { try saveIfNeeded() } catch { lastError = error.localizedDescription }
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        let delay = autosaveDelay
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Reads a project file as text (used by AI context building and Shortcuts).
    func read(_ path: String) throws -> String {
        if path == openFile { return text }
        return try String(contentsOf: ProjectPaths.resolve(path, in: project.url), encoding: .utf8)
    }

    /// Writes a project file. If it is the open document, the editor is updated too.
    func write(_ path: String, contents: String) throws {
        let normalized = try ProjectPaths.normalize(path)
        let url = try ProjectPaths.resolve(normalized, in: project.url)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        if normalized == openFile {
            savedText = contents
            text = contents
            isDirty = false
        }
        saveRevision += 1
        reloadFiles()
    }

    func jump(toLine line: Int, in path: String? = nil) {
        if let path, path != openFile, files.contains(path) { open(path) }
        jumpRequest = JumpRequest(line: line)
    }

    // MARK: File operations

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

    func createFolder(_ path: String) {
        do {
            let url = try ProjectPaths.resolve(path, in: project.url)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            reloadFiles()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func rename(_ path: String, to newPath: String) {
        do {
            try saveIfNeeded()
            let from = try ProjectPaths.resolve(path, in: project.url)
            let normalized = try ProjectPaths.normalize(newPath)
            let to = try ProjectPaths.resolve(normalized, in: project.url)
            guard !fm.fileExists(atPath: to.path) else {
                lastError = "\"\(normalized)\" already exists."
                return
            }
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: from, to: to)
            if let open = openFile {
                if open == path {
                    openFile = normalized
                } else if open.hasPrefix(path + "/") {
                    openFile = normalized + open.dropFirst(path.count)
                }
            }
            reloadFiles()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Deletes a file or a folder (recursively).
    func delete(_ path: String) {
        do {
            let url = try ProjectPaths.resolve(path, in: project.url)
            try fm.removeItem(at: url)
            if let open = openFile, open == path || open.hasPrefix(path + "/") {
                autosaveTask?.cancel()
                openFile = nil
                savedText = ""
                text = ""
                isDirty = false
                documentVersion += 1
            }
            reloadFiles()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Kept for compatibility with phase 1 callers.
    func deleteFile(_ path: String) { delete(path) }
}

/// A node in the project file tree.
struct FileNode: Identifiable, Hashable {
    let path: String
    let name: String
    let isDirectory: Bool
    var children: [FileNode]?

    var id: String { path }

    /// Builds a sorted tree (folders first) from flat relative paths.
    static func tree(files: [String], directories: [String]) -> [FileNode] {
        final class Builder {
            var dirs: [String: Builder] = [:]
            var files: Set<String> = []
        }
        let root = Builder()
        func node(for components: [Substring]) -> Builder {
            var current = root
            for c in components {
                let key = String(c)
                if let next = current.dirs[key] { current = next } else {
                    let next = Builder()
                    current.dirs[key] = next
                    current = next
                }
            }
            return current
        }
        for dir in directories { _ = node(for: dir.split(separator: "/")) }
        for file in files {
            let parts = file.split(separator: "/")
            guard let last = parts.last else { continue }
            node(for: Array(parts.dropLast())).files.insert(String(last))
        }
        func build(_ b: Builder, prefix: String) -> [FileNode] {
            let order: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
            let folders = b.dirs.keys.sorted(by: order).map { name -> FileNode in
                let path = prefix.isEmpty ? name : "\(prefix)/\(name)"
                return FileNode(path: path, name: name, isDirectory: true, children: build(b.dirs[name]!, prefix: path))
            }
            let leaves = b.files.sorted(by: order).map { name in
                FileNode(path: prefix.isEmpty ? name : "\(prefix)/\(name)", name: name, isDirectory: false, children: nil)
            }
            return folders + leaves
        }
        return build(root, prefix: "")
    }
}
