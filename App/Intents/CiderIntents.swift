import AppIntents
import CoreSpotlight
import Foundation

// MARK: - Entities

/// A Cider project, selectable in Shortcuts parameters.
struct ProjectEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Cider Project"
    static var defaultQuery = ProjectQuery()

    var id: String   // project folder name
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(id)", image: .init(systemName: "folder"))
    }
}

struct ProjectQuery: EntityStringQuery {
    @MainActor
    private func all() -> [ProjectEntity] {
        let store = ProjectStore()
        return store.projects.map { ProjectEntity(id: $0.name) }
    }

    func entities(for identifiers: [String]) async throws -> [ProjectEntity] {
        await all().filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [ProjectEntity] {
        await all().filter { $0.id.localizedCaseInsensitiveContains(string) }
    }

    func suggestedEntities() async throws -> [ProjectEntity] {
        await all()
    }
}

@available(iOS 18.0, *)
extension ProjectEntity: IndexedEntity {}

/// Keeps projects searchable in Spotlight (iOS 18+). Tapping a result runs `OpenProjectIntent`.
enum SpotlightIndexer {
    @MainActor
    static func update(_ projects: [Project]) {
        guard #available(iOS 18.0, *) else { return }
        let entities = projects.map { ProjectEntity(id: $0.name) }
        Task {
            let index = CSSearchableIndex.default()
            try? await index.deleteAllSearchableItems()
            try? await index.indexAppEntities(entities)
        }
    }
}

enum TemplateChoice: String, AppEnum, CaseIterable {
    case html = "html-app"
    case python = "py-app"
    case todo = "todo-pwa"
    case game = "canvas-game"
    case data = "py-data"
    case shortcutTool = "shortcut-tool"
    case notes = "notes"

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Template"
    static var caseDisplayRepresentations: [TemplateChoice: DisplayRepresentation] = [
        .html: "HTML / JavaScript app",
        .python: "Python app",
        .todo: "To-do list",
        .game: "Canvas game",
        .data: "Python data & charts",
        .shortcutTool: "Shortcuts tool",
        .notes: "Notes",
    ]
}

struct IntentFailure: LocalizedError, CustomLocalizedStringResourceConvertible {
    let message: String
    var errorDescription: String? { message }
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

@MainActor
private func lookupProject(_ entity: ProjectEntity) throws -> Project {
    let store = ProjectStore()
    guard let project = store.projects.first(where: { $0.name == entity.id }) else {
        throw IntentFailure(message: "There is no project named \(entity.id).")
    }
    return project
}

// MARK: - Run

struct RunProjectIntent: AppIntent {
    static var title: LocalizedStringResource = "Run Cider Project"
    static var description = IntentDescription(
        "Runs a project without showing it and returns its output. In the app, read the input with `await cider.shortcut.input()` and return a result with `cider.shortcut.output(value)`; otherwise everything it logs is returned.")

    @Parameter(title: "Project") var project: ProjectEntity
    @Parameter(title: "Input", inputOptions: .init(multiline: true)) var input: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$project)") { \.$input }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let target = try lookupProject(project)
        let output = try await HeadlessRunner().runProject(at: target.url, input: input)
        return .result(value: output)
    }
}

struct RunJavaScriptIntent: AppIntent {
    static var title: LocalizedStringResource = "Run JavaScript"
    static var description = IntentDescription(
        "Runs JavaScript in Cider and returns the result. Use `return` for the result, `await` is allowed, and `await cider.shortcut.input()` gives the input.")

    @Parameter(title: "Code", inputOptions: .init(multiline: true)) var code: String
    @Parameter(title: "Input") var input: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Run JavaScript \(\.$code)") { \.$input }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await HeadlessRunner().runJavaScript(code, input: input))
    }
}

struct RunPythonIntent: AppIntent {
    static var title: LocalizedStringResource = "Run Python"
    static var description = IntentDescription(
        "Runs Python (Pyodide) and returns the value of the last line, or what it prints. The input is available as `input_text`.")

    @Parameter(title: "Code", inputOptions: .init(multiline: true)) var code: String
    @Parameter(title: "Input") var input: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Run Python \(\.$code)") { \.$input }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        return .result(value: try await HeadlessRunner().runPython(Self.prelude(input: input) + code, input: input))
    }

    /// Defines `input_text` (a JSON string literal is also a valid Python string literal).
    nonisolated static func prelude(input: String?) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let literal = (try? String(decoding: encoder.encode(input ?? ""), as: UTF8.self)) ?? "\"\""
        return "input_text = \(literal)\n"
    }
}

// MARK: - Projects

struct OpenProjectIntent: OpenIntent {
    static var title: LocalizedStringResource = "Open Cider Project"
    static var description = IntentDescription("Opens a project in Cider, and can run it right away.")
    static var openAppWhenRun = true

    @Parameter(title: "Project") var target: ProjectEntity
    // Optional: an OpenIntent may have `target` as its only required parameter.
    @Parameter(title: "Run", description: "Run the project after opening it (default: on).") var run: Bool?

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target)") { \.$run }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppRouter.shared.open(try lookupProject(target), run: run ?? true)
        return .result()
    }
}

struct CreateProjectIntent: AppIntent {
    static var title: LocalizedStringResource = "Create Cider Project"
    static var description = IntentDescription("Creates a new project from a template.")

    @Parameter(title: "Name") var name: String
    @Parameter(title: "Template", default: .html) var template: TemplateChoice

    static var parameterSummary: some ParameterSummary {
        Summary("Create \(\.$template) named \(\.$name)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ProjectEntity> {
        let store = ProjectStore()
        let chosen = ProjectTemplate.all.first { $0.id == template.rawValue } ?? ProjectTemplate.all[0]
        let created = try store.create(name: name, template: chosen)
        return .result(value: ProjectEntity(id: created.name))
    }
}

struct GetProjectsIntent: AppIntent {
    static var title: LocalizedStringResource = "Get Cider Projects"
    static var description = IntentDescription("Returns all projects.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ProjectEntity]> {
        .result(value: ProjectStore().projects.map { ProjectEntity(id: $0.name) })
    }
}

// MARK: - Files

struct ReadProjectFileIntent: AppIntent {
    static var title: LocalizedStringResource = "Read Cider Project File"
    static var description = IntentDescription("Returns the text of a file in a project, for example data/notes.json.")

    @Parameter(title: "Project") var project: ProjectEntity
    @Parameter(title: "Path") var path: String

    static var parameterSummary: some ParameterSummary {
        Summary("Read \(\.$path) in \(\.$project)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let url = try ProjectPaths.resolve(path, in: try lookupProject(project).url)
        return .result(value: try String(contentsOf: url, encoding: .utf8))
    }
}

struct WriteProjectFileIntent: AppIntent {
    static var title: LocalizedStringResource = "Write Cider Project File"
    static var description = IntentDescription("Writes or appends text to a file in a project. Folders are created as needed.")

    @Parameter(title: "Project") var project: ProjectEntity
    @Parameter(title: "Path") var path: String
    @Parameter(title: "Text", inputOptions: .init(multiline: true)) var text: String
    @Parameter(title: "Append", default: false) var append: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Write \(\.$text) to \(\.$path) in \(\.$project)") { \.$append }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let url = try ProjectPaths.resolve(path, in: try lookupProject(project).url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var contents = text
        if append, let existing = try? String(contentsOf: url, encoding: .utf8) {
            contents = existing + (existing.hasSuffix("\n") || existing.isEmpty ? "" : "\n") + text
        }
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return .result()
    }
}

// MARK: - AI

struct AskModelIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Cider's Model"
    static var description = IntentDescription(
        "Sends a prompt to the model selected in Cider (on-device by default) and returns the answer. Local models run on the GPU, so Cider opens to answer.")
    static var openAppWhenRun = true

    @Parameter(title: "Prompt", inputOptions: .init(multiline: true)) var prompt: String
    @Parameter(title: "Project for context") var project: ProjectEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Ask \(\.$prompt)") { \.$project }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        var messages = [ChatMessage(role: .system, content: "You are a concise, helpful assistant.")]
        if let project {
            let workspace = ProjectWorkspace(project: try lookupProject(project))
            messages = ContextBuilder.forCurrentDevice.messages(request: prompt, history: [], files: workspace.files,
                                                 openFile: workspace.openFile, read: { try? workspace.read($0) }, errors: [])
        } else {
            messages.append(ChatMessage(role: .user, content: prompt))
        }
        var reply = ""
        for try await chunk in ModelManager.shared.currentProvider().stream(messages, options: GenerationOptions(maxTokens: 800)) {
            reply += chunk
        }
        return .result(value: AssistantViewModel.stripThinking(reply))
    }
}

// MARK: - Git

struct GitPullIntent: AppIntent {
    static var title: LocalizedStringResource = "Pull Cider Project"
    static var description = IntentDescription("Pulls the latest commits from the project's Git remote.")

    @Parameter(title: "Project") var project: ProjectEntity

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let git = GitService(root: try lookupProject(project).url)
        try await git.pull()
        let head = try await git.log(depth: 1).first
        return .result(value: head.map { "At \($0.oid.prefix(7)): \($0.message.trimmingCharacters(in: .whitespacesAndNewlines))" } ?? "Up to date")
    }
}

struct GitCommitAndPushIntent: AppIntent {
    static var title: LocalizedStringResource = "Commit and Push Cider Project"
    static var description = IntentDescription("Commits all changes in a project and pushes them to its Git remote.")

    @Parameter(title: "Project") var project: ProjectEntity
    @Parameter(title: "Message") var message: String
    @Parameter(title: "Push", default: true) var push: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Commit \(\.$project) with \(\.$message)") { \.$push }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let git = GitService(root: try lookupProject(project).url)
        let changes = try await git.status()
        var oid = ""
        if !changes.isEmpty { oid = try await git.commitAll(message: message) }
        if push { try await git.push() }
        return .result(value: changes.isEmpty ? "Nothing to commit" : "Committed \(changes.count) file(s) as \(oid.prefix(7))")
    }
}

// MARK: - Siri / Spotlight

struct CiderShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenProjectIntent(), phrases: [
            "Run \(\.$target) in \(.applicationName)",
            "Open \(\.$target) in \(.applicationName)",
        ], shortTitle: "Run Project", systemImageName: "play.fill")
        AppShortcut(intent: RunProjectIntent(), phrases: [
            "Get output of \(\.$project) from \(.applicationName)",
        ], shortTitle: "Run in Background", systemImageName: "gearshape.2")
        AppShortcut(intent: AskModelIntent(), phrases: [
            "Ask \(.applicationName)",
        ], shortTitle: "Ask Model", systemImageName: "sparkles")
        AppShortcut(intent: CreateProjectIntent(), phrases: [
            "Create a project in \(.applicationName)",
        ], shortTitle: "New Project", systemImageName: "plus")
    }
}
