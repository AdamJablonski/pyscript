import Foundation
import SwiftUI

extension Notification.Name {
    static let ciderTestEvent = Notification.Name("ciderTestEvent")
}

/// Shows `UITestSupport.events` at the bottom of the screen (UI-test mode only).
struct TestEventOverlay: View {
    @State private var lines: [String] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element) }
        }
        .font(.system(size: 9, design: .monospaced))
        .padding(4)
        .background(.yellow.opacity(0.85))
        .allowsHitTesting(false)
        .onReceive(NotificationCenter.default.publisher(for: .ciderTestEvent)) { _ in lines = UITestSupport.events }
        .onAppear { lines = UITestSupport.events }
    }
}

/// Deterministic state for the screenshot UI tests (launch argument `-uiTesting`).
enum UITestSupport {
    static let isActive = ProcessInfo.processInfo.arguments.contains("-uiTesting")
    /// `-uiTestingEvents` also shows the event log on screen (for diagnosing UI tests).
    static let showsEvents = isActive && ProcessInfo.processInfo.arguments.contains("-uiTestingEvents")

    /// Demo projects created from the templates.
    static let demoProjects: [(name: String, template: String)] = [
        ("To-do", "todo-pwa"),
        ("Comet Dodge", "canvas-game"),
        ("Commute Log", "py-data"),
        ("Text Tool", "shortcut-tool"),
        ("Hello Python", "py-app"),
        ("Notes", "notes"),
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

    /// Recent app events, shown on screen in UI-test mode to diagnose navigation problems.
    @MainActor static var events: [String] = []
    @MainActor static func log(_ event: String) {
        guard isActive else { return }
        let stamp = String(format: "%.1f", ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1000))
        events.append("\(stamp) \(event)")
        if events.count > 12 { events.removeFirst(events.count - 12) }
        // Async: events can be logged during a SwiftUI update.
        DispatchQueue.main.async { NotificationCenter.default.post(name: .ciderTestEvent, object: nil) }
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
