import SwiftUI
import UIKit

/// Central navigation so deep links, Home Screen quick actions, Siri and Shortcuts can open projects.
@MainActor
final class AppRouter: ObservableObject {
    static let shared = AppRouter()

    @Published var path: [Project] = [] {
        didSet { UITestSupport.log("path \(oldValue.map(\.name)) → \(path.map(\.name))") }
    }
    /// When set, the workspace starts a run as soon as it opens.
    @Published var runOnOpen: String?

    private let recentsKey = "recentProjects"

    func open(_ project: Project, run: Bool = false) {
        runOnOpen = run ? project.name : nil
        path = [project]
        noteRecent(project.name)
    }

    func open(named name: String, in store: ProjectStore, run: Bool = false) -> Bool {
        store.reload()
        guard let project = store.projects.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return false }
        open(project, run: run)
        return true
    }

    // MARK: Recents + quick actions

    var recentNames: [String] { UserDefaults.standard.stringArray(forKey: recentsKey) ?? [] }

    func noteRecent(_ name: String) {
        var names = recentNames.filter { $0 != name }
        names.insert(name, at: 0)
        UserDefaults.standard.set(Array(names.prefix(8)), forKey: recentsKey)
        QuickActions.update(recent: Array(names.prefix(4)))
    }

    // MARK: URLs

    /// cider://open?project=Name[&run=1], cider://x-callback/… (Shortcuts results)
    func handle(url: URL, store: ProjectStore) {
        guard url.scheme == ProjectSchemeHandler.scheme else { return }
        if url.host == "x-callback" {
            ShortcutsBridge.shared.handleCallback(url)
            return
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first(where: { $0.name == name })?.value }
        switch url.host {
        case "open", "run":
            if let name = value("project") {
                _ = open(named: name, in: store, run: url.host == "run" || value("run") == "1")
            }
        default:
            break
        }
    }
}

enum QuickActions {
    static let openType = "dev.cider.open-project"

    @MainActor
    static func update(recent names: [String]) {
        UIApplication.shared.shortcutItems = names.map { name in
            UIApplicationShortcutItem(type: openType, localizedTitle: name, localizedSubtitle: "Run",
                                      icon: UIApplicationShortcutIcon(systemImageName: "play.fill"),
                                      userInfo: ["project": name as NSString])
        }
    }

    /// Stored until the UI is ready (cold launch).
    @MainActor static var pending: String?

    @MainActor
    static func handle(_ item: UIApplicationShortcutItem) {
        guard item.type == openType, let name = item.userInfo?["project"] as? String else { return }
        pending = name
        NotificationCenter.default.post(name: .ciderQuickAction, object: nil)
    }
}

extension Notification.Name {
    static let ciderQuickAction = Notification.Name("ciderQuickAction")
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem {
            MainActor.assumeIsolated { QuickActions.handle(item) }
        }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated { QuickActions.handle(shortcutItem) }
        completionHandler(true)
    }
}

/// Runs shortcuts from the Shortcuts app through x-callback-url and returns their text output.
@MainActor
final class ShortcutsBridge {
    static let shared = ShortcutsBridge()

    private var pending: [String: CheckedContinuation<String, Error>] = [:]

    struct ShortcutError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func runURL(name: String, input: String?, id: String) -> URL? {
        var components = URLComponents(string: "shortcuts://x-callback-url/run-shortcut")
        var items = [URLQueryItem(name: "name", value: name)]
        if let input {
            items.append(URLQueryItem(name: "input", value: "text"))
            items.append(URLQueryItem(name: "text", value: input))
        }
        items.append(URLQueryItem(name: "x-success", value: "cider://x-callback/success?id=\(id)"))
        items.append(URLQueryItem(name: "x-error", value: "cider://x-callback/error?id=\(id)"))
        items.append(URLQueryItem(name: "x-cancel", value: "cider://x-callback/cancel?id=\(id)"))
        components?.queryItems = items
        return components?.url
    }

    func run(name: String, input: String?) async throws -> String {
        guard !name.isEmpty else { throw ShortcutError(message: "Give the name of a shortcut.") }
        let id = UUID().uuidString
        guard let url = Self.runURL(name: name, input: input, id: id) else { throw ShortcutError(message: "Bad shortcut name.") }
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            UIApplication.shared.open(url) { [weak self] opened in
                guard !opened else { return }
                Task { @MainActor in
                    self?.pending.removeValue(forKey: id)?.resume(throwing: ShortcutError(message: "Could not open the Shortcuts app."))
                }
            }
        }
    }

    func handleCallback(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let id = items.first(where: { $0.name == "id" })?.value,
              let continuation = pending.removeValue(forKey: id) else { return }
        switch url.path {
        case "/success":
            continuation.resume(returning: items.first(where: { $0.name == "result" })?.value ?? "")
        case "/cancel":
            continuation.resume(throwing: ShortcutError(message: "The shortcut was cancelled."))
        default:
            let message = items.first(where: { $0.name == "errorMessage" })?.value ?? "The shortcut failed."
            continuation.resume(throwing: ShortcutError(message: message))
        }
    }
}
