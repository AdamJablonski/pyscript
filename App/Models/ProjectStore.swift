import Foundation

struct Project: Identifiable, Hashable {
    let url: URL
    var id: String { url.lastPathComponent }
    var name: String { url.lastPathComponent }
}

struct ProjectTemplate: Identifiable, Hashable {
    let id: String
    let title: String
    var summary: String = ""
    var systemImage: String = "doc"

    static let all: [ProjectTemplate] = [
        ProjectTemplate(id: "html-app", title: "HTML / JavaScript app",
                        summary: "A minimal starting point.", systemImage: "chevron.left.forwardslash.chevron.right"),
        ProjectTemplate(id: "py-app", title: "Python app",
                        summary: "Python with Pyodide, updating the page.", systemImage: "terminal"),
        ProjectTemplate(id: "todo-pwa", title: "To-do list",
                        summary: "Saves offline; export it as an installable web app.", systemImage: "checklist"),
        ProjectTemplate(id: "canvas-game", title: "Canvas game",
                        summary: "Touch controls, animation and haptics.", systemImage: "gamecontroller"),
        ProjectTemplate(id: "py-data", title: "Python data & charts",
                        summary: "pandas and matplotlib on a CSV file.", systemImage: "chart.bar.xaxis"),
        ProjectTemplate(id: "shortcut-tool", title: "Shortcuts tool",
                        summary: "A text tool you can run from the Shortcuts app.", systemImage: "square.2.layers.3d"),
        ProjectTemplate(id: "notes", title: "Notes",
                        summary: "Markdown notes for focus mode; Run shows them as pages.", systemImage: "note.text"),
    ]
}

enum ProjectStoreError: LocalizedError, Equatable {
    case invalidName
    case alreadyExists(String)
    case templateMissing(String)

    var errorDescription: String? {
        switch self {
        case .invalidName: return "Use letters, numbers, spaces, '-', '_' or '.', and don't start with '.'."
        case .alreadyExists(let n): return "A project named \"\(n)\" already exists."
        case .templateMissing(let t): return "Template \"\(t)\" is missing from the app bundle."
        }
    }
}

/// Projects live in `Documents/Projects/<name>/` so they are visible in the Files app.
@MainActor
final class ProjectStore: ObservableObject {
    @Published private(set) var projects: [Project] = []

    let root: URL
    let templatesRoot: URL?
    private let fm = FileManager.default

    init(root: URL? = nil, templatesRoot: URL? = Bundle.main.url(forResource: "Templates", withExtension: nil)) {
        self.root = root ?? FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Projects", isDirectory: true)
        self.templatesRoot = templatesRoot
        try? fm.createDirectory(at: self.root, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        UITestSupport.log("store.reload")
        let urls = (try? fm.contentsOfDirectory(at: root,
                                                includingPropertiesForKeys: [.isDirectoryKey],
                                                options: [.skipsHiddenFiles])) ?? []
        projects = urls
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { Project(url: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func isValidName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.hasPrefix(".") else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        return trimmed.unicodeScalars.allSatisfy(allowed.contains)
    }

    @discardableResult
    func create(name: String, template: ProjectTemplate = ProjectTemplate.all[0]) throws -> Project {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard Self.isValidName(trimmed) else { throw ProjectStoreError.invalidName }
        let dest = root.appendingPathComponent(trimmed, isDirectory: true)
        guard !fm.fileExists(atPath: dest.path) else { throw ProjectStoreError.alreadyExists(trimmed) }

        if let source = templatesRoot?.appendingPathComponent(template.id, isDirectory: true),
           fm.fileExists(atPath: source.path) {
            try fm.copyItem(at: source, to: dest)
        } else {
            throw ProjectStoreError.templateMissing(template.id)
        }
        reload()
        return Project(url: dest)
    }

    /// Creates an empty project folder (used for cloning).
    @discardableResult
    func createEmpty(name: String) throws -> Project {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard Self.isValidName(trimmed) else { throw ProjectStoreError.invalidName }
        let dest = root.appendingPathComponent(trimmed, isDirectory: true)
        guard !fm.fileExists(atPath: dest.path) else { throw ProjectStoreError.alreadyExists(trimmed) }
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        reload()
        return Project(url: dest)
    }

    /// "https://github.com/user/my-app.git" → "my-app"
    nonisolated static func suggestedName(forRepoURL url: String) -> String {
        var name = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasSuffix("/") { name.removeLast() }
        name = (name as NSString).lastPathComponent
        if name.hasSuffix(".git") { name.removeLast(4) }
        return name
    }

    func delete(_ project: Project) throws {
        try fm.removeItem(at: project.url)
        reload()
    }
}
