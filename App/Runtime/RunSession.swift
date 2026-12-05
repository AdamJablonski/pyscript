import Foundation
import UIKit

struct ConsoleEntry: Identifiable, Equatable {
    enum Level: String {
        case log, info, warn, error, debug, system
    }

    let id = UUID()
    let date = Date()
    let level: Level
    let message: String
    /// Location for runtime errors ("app.js:12:5"); used later by the AI fix loop.
    var location: String?
    var stack: String?
}

/// Collects output from one running app. Messages come from `cider-bridge.js`.
@MainActor
final class RunSession: ObservableObject {
    @Published private(set) var entries: [ConsoleEntry] = []
    /// Changing this makes the runner rebuild its web view (a fresh run).
    @Published private(set) var runID = UUID()

    static let maxEntries = 1_000

    var errors: [ConsoleEntry] { entries.filter { $0.level == .error } }

    func restart() {
        entries.removeAll()
        runID = UUID()
    }

    func clear() {
        entries.removeAll()
    }

    func append(_ entry: ConsoleEntry) {
        entries.append(entry)
        if entries.count > Self.maxEntries {
            entries.removeFirst(entries.count - Self.maxEntries)
        }
    }

    /// Handles a message body posted to `window.webkit.messageHandlers.cider`.
    func handle(message body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return }
        switch type {
        case "console":
            let level = ConsoleEntry.Level(rawValue: dict["level"] as? String ?? "log") ?? .log
            append(ConsoleEntry(level: level, message: dict["message"] as? String ?? ""))
        case "error":
            var location: String?
            if let source = dict["source"] as? String, !source.isEmpty {
                let file = URL(string: source)?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? source
                let line = (dict["line"] as? NSNumber)?.intValue ?? 0
                let column = (dict["column"] as? NSNumber)?.intValue ?? 0
                location = "\(file):\(line):\(column)"
            }
            append(ConsoleEntry(level: .error, message: dict["message"] as? String ?? "Unknown error",
                                location: location, stack: dict["stack"] as? String))
        case "haptic":
            Self.playHaptic(dict["style"] as? String ?? "medium")
        default:
            break
        }
    }

    static func playHaptic(_ style: String) {
        switch style {
        case "light": UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case "heavy": UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
        case "warning": UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case "error": UINotificationFeedbackGenerator().notificationOccurred(.error)
        default: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }
}
