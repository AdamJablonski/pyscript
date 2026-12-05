import Foundation
import WebKit
import UIKit
import UserNotifications
import CoreLocation
import CryptoKit

/// Native functions behind `window.cider.*` that return values (WKScriptMessageHandlerWithReply).
/// Every file path is resolved inside the project folder with `ProjectPaths`.
@MainActor
final class RunnerAPI: NSObject, WKScriptMessageHandlerWithReply {
    let projectRoot: URL
    /// Set when the app runs from Shortcuts: `cider.shortcut.input` / `output()`.
    var shortcutInput: String?
    var onShortcutOutput: ((String) -> Void)?
    private var locationFetcher: LocationFetcher?

    init(projectRoot: URL) {
        self.projectRoot = projectRoot
    }

    /// Persistent, per-project storage for localStorage / IndexedDB (iOS 17+).
    static func dataStore(for projectRoot: URL) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: storeID(for: projectRoot))
    }

    static func storeID(for projectRoot: URL) -> UUID {
        let digest = SHA256.hash(data: Data(("cider-project:" + projectRoot.lastPathComponent).utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5-style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else {
            replyHandler(nil, "Bad request")
            return
        }
        Task {
            do {
                replyHandler(try await handle(op, body), nil)
            } catch {
                replyHandler(nil, error.localizedDescription)
            }
        }
    }

    struct APIError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    func handle(_ op: String, _ body: [String: Any]) async throws -> Any? {
        switch op {
        case "files.read":
            let url = try ProjectPaths.resolve(body["path"] as? String ?? "", in: projectRoot)
            return try String(contentsOf: url, encoding: .utf8)
        case "files.write":
            let url = try ProjectPaths.resolve(body["path"] as? String ?? "", in: projectRoot)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (body["text"] as? String ?? "").write(to: url, atomically: true, encoding: .utf8)
            return true
        case "files.list":
            let fm = FileManager.default
            let base = projectRoot.resolvingSymlinksInPath().path + "/"
            var out: [String] = []
            if let e = fm.enumerator(at: projectRoot, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                for case let url as URL in e where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                    let p = url.resolvingSymlinksInPath().path
                    if p.hasPrefix(base) { out.append(String(p.dropFirst(base.count))) }
                }
            }
            return out.sorted()
        case "clipboard.read":
            return UIPasteboard.general.string ?? ""
        case "clipboard.write":
            UIPasteboard.general.string = body["text"] as? String ?? ""
            return true
        case "share":
            return try await share(body)
        case "notify":
            return try await notify(body)
        case "location":
            let fetcher = LocationFetcher()
            locationFetcher = fetcher
            defer { locationFetcher = nil }
            let location = try await fetcher.fetch()
            return ["latitude": location.coordinate.latitude, "longitude": location.coordinate.longitude,
                    "accuracy": location.horizontalAccuracy, "altitude": location.altitude]
        case "shortcut.input":
            return shortcutInput ?? NSNull()
        case "shortcut.output":
            let value = body["value"] as? String ?? ""
            onShortcutOutput?(value)
            return true
        case "runShortcut":
            return try await ShortcutsBridge.shared.run(name: body["name"] as? String ?? "", input: body["input"] as? String)
        default:
            throw APIError(message: "Unknown cider API: \(op)")
        }
    }

    private func share(_ body: [String: Any]) async throws -> Bool {
        var items: [Any] = []
        if let text = body["text"] as? String, !text.isEmpty { items.append(text) }
        if let link = body["url"] as? String, let url = URL(string: link) { items.append(url) }
        if let path = body["file"] as? String { items.append(try ProjectPaths.resolve(path, in: projectRoot)) }
        guard !items.isEmpty, let presenter = UIApplication.shared.topViewController else { return false }
        return await withCheckedContinuation { continuation in
            let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
            controller.completionWithItemsHandler = { _, completed, _, _ in continuation.resume(returning: completed) }
            controller.popoverPresentationController?.sourceView = presenter.view
            controller.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            presenter.present(controller, animated: true)
        }
    }

    private func notify(_ body: [String: Any]) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else { return false }
        let content = UNMutableNotificationContent()
        content.title = body["title"] as? String ?? "Cider"
        content.body = body["body"] as? String ?? ""
        content.sound = .default
        let seconds = max(1, (body["seconds"] as? NSNumber)?.doubleValue ?? 1)
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content,
                                            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false))
        try await center.add(request)
        return true
    }
}

/// One-shot location request.
@MainActor
final class LocationFetcher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var continuation: CheckedContinuation<CLLocation, Error>?

    func fetch() async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .denied, .restricted: fail(RunnerAPI.APIError(message: "Location access is off for Cider in Settings."))
            default: manager.requestLocation()
            }
        }
    }

    private func fail(_ error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard self.continuation != nil else { return }
            switch status {
            case .authorizedWhenInUse, .authorizedAlways: self.manager.requestLocation()
            case .denied, .restricted: self.fail(RunnerAPI.APIError(message: "Location access was denied."))
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in
            self.continuation?.resume(returning: location)
            self.continuation = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.fail(error) }
    }
}

extension UIApplication {
    var topViewController: UIViewController? {
        let scene = connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
            ?? connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}
