import Foundation

/// Deterministic state for the screenshot UI tests (launch argument `-uiTesting`).
enum UITestSupport {
    static let isActive = ProcessInfo.processInfo.arguments.contains("-uiTesting")

    /// Demo projects created from the templates.
    static let demoProjects: [(name: String, template: String)] = [
        ("To-do", "todo-pwa"),
        ("Comet Dodge", "canvas-game"),
        ("Commute Log", "py-data"),
        ("Text Tool", "shortcut-tool"),
        ("Hello Python", "py-app"),
    ]

    /// Replaces all projects with the demo projects and selects the scripted mock model.
    @MainActor
    static func prepare(store: ProjectStore) {
        guard isActive else { return }
        for project in store.projects { try? store.delete(project) }
        for demo in demoProjects {
            if let template = ProjectTemplate.all.first(where: { $0.id == demo.template }) {
                _ = try? store.create(name: demo.name, template: template)
            }
        }
        ModelManager.shared.choice = .mock
        UserDefaults.standard.removeObject(forKey: "recentProjects")
    }

    /// The mock model's reply in UI tests: a short answer with one edit, so the review screen shows a diff.
    static let mockReply = """
    Sure. I'll rename the list and add a subtitle.

    index.html
    <<<<<<< SEARCH
          <h1>To-do</h1>
    =======
          <h1>Train to-do</h1>
          <p class="subtitle">Things to sort out on the way home</p>
    >>>>>>> REPLACE
    """
}
