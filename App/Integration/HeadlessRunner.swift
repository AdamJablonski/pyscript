import Foundation
import WebKit
import UIKit

/// Runs a project or a code snippet in an off-screen WKWebView, for Shortcuts and Siri.
///
/// Output, in order of preference:
/// 1. the value passed to `cider.shortcut.output(value)`,
/// 2. for snippets: the value of the last expression,
/// 3. otherwise: everything the app logged with `console.log` / `print`.
@MainActor
final class HeadlessRunner: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    struct RunError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private var webView: WKWebView?
    private var api: RunnerAPI?
    private var logs: [String] = []
    private var errors: [String] = []
    private var output: String?
    private var finished: CheckedContinuation<Void, Never>?
    private var loaded: CheckedContinuation<Void, Error>?

    nonisolated static let defaultTimeout: Duration = .seconds(25)

    /// Runs `index.html` of a project and waits for `cider.shortcut.output()` or the timeout.
    func runProject(at root: URL, input: String?, timeout: Duration = defaultTimeout) async throws -> String {
        try await load(root: root, shortcutInput: input ?? "")
        if output == nil {
            await waitForOutput(timeout: timeout)
        }
        tearDown()
        return try result()
    }

    /// What a project printed while it ran: for the assistant's `run_project` tool.
    struct RunReport: Equatable, Sendable {
        var output: String?
        var logs: [String]
        var errors: [String]
    }

    /// Loads a project, lets it run for `duration` (or until it calls `cider.shortcut.output`),
    /// and returns everything it logged, including errors.
    func runProjectReport(at root: URL, duration: Duration = .seconds(5)) async throws -> RunReport {
        try await load(root: root, shortcutInput: nil)
        if output == nil { await waitForOutput(timeout: duration) }
        tearDown()
        return RunReport(output: output, logs: logs, errors: errors)
    }

    /// Evaluates JavaScript (async allowed; `return` the result) in an empty page.
    func runJavaScript(_ code: String, input: String?, timeout: Duration = defaultTimeout) async throws -> String {
        let root = try Self.scratchFolder()
        try await load(root: root, shortcutInput: input ?? "")
        let value = try await evaluate(code, timeout: timeout)
        tearDown()
        if let output { return output }
        if !errors.isEmpty { throw RunError(message: errors.joined(separator: "\n")) }
        return value ?? logs.joined(separator: "\n")
    }

    /// Runs Python with Pyodide and returns the last expression's value (or printed output).
    func runPython(_ code: String, input: String?, timeout: Duration = .seconds(60)) async throws -> String {
        let script = """
        const r = await cider.runPython(code, { filename: "shortcut.py" });
        if (r === undefined || r === null) return null;
        if (r && typeof r.toJs === "function") {
          try { return JSON.stringify(r.toJs({ dict_converter: Object.fromEntries })); } finally { r.destroy && r.destroy(); }
        }
        return typeof r === "string" ? r : JSON.stringify(r);
        """
        let root = try Self.scratchFolder()
        try await load(root: root, shortcutInput: input ?? "")
        let value = try await evaluate(script, arguments: ["code": code], timeout: timeout)
        tearDown()
        if let output { return output }
        if !errors.isEmpty { throw RunError(message: errors.joined(separator: "\n")) }
        let printed = logs.filter { $0 != "Starting Python…" }.joined(separator: "\n")
        if let value, value != "null" { return printed.isEmpty ? value : printed + "\n" + value }
        return printed
    }

    // MARK: Internals

    static func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cider-shortcuts", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let index = folder.appendingPathComponent("index.html")
        if !FileManager.default.fileExists(atPath: index.path) {
            try "<!doctype html><meta charset=utf-8><title>Cider</title><body></body>".write(to: index, atomically: true, encoding: .utf8)
        }
        return folder
    }

    /// `shortcutInput` non-nil marks "running from Shortcuts" (`cider.shortcut.input()` returns it).
    private func load(root: URL, shortcutInput: String?) async throws {
        let api = RunnerAPI(projectRoot: root)
        api.shortcutInput = shortcutInput
        api.onShortcutOutput = { [weak self] value in
            self?.output = value
            self?.finished?.resume()
            self?.finished = nil
        }
        self.api = api
        let config = RunnerWebView.makeConfiguration(projectRoot: root, api: api)
        config.userContentController.add(WeakScriptMessageHandler(self), name: "cider")
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView.navigationDelegate = self
        webView.isHidden = true
        // Attach to a window when there is one, so timers and rendering are not throttled.
        UIApplication.shared.topViewController?.view.window?.addSubview(webView)
        self.webView = webView
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            loaded = continuation
            webView.load(URLRequest(url: ProjectSchemeHandler.entryURL))
        }
    }

    private func evaluate(_ code: String, arguments: [String: Any] = [:], timeout: Duration) async throws -> String? {
        guard let webView else { throw RunError(message: "The runner is not ready.") }
        let task = Task { @MainActor () -> Any? in
            try await webView.callAsyncJavaScript(code, arguments: arguments, in: nil, contentWorld: .page)
        }
        let timer = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            task.cancel()
        }
        defer { timer.cancel() }
        do {
            let value = try await task.value
            switch value {
            case nil, is NSNull: return nil
            case let s as String: return s
            case let n as NSNumber: return n.stringValue
            case let other?:
                if JSONSerialization.isValidJSONObject(other), let data = try? JSONSerialization.data(withJSONObject: other) {
                    return String(decoding: data, as: UTF8.self)
                }
                return "\(other)"
            }
        } catch {
            tearDown()
            throw RunError(message: (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)
        }
    }

    private func waitForOutput(timeout: Duration) async {
        let timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.finished?.resume()
            self?.finished = nil
        }
        await withCheckedContinuation { continuation in
            if output != nil { continuation.resume() } else { finished = continuation }
        }
        timer.cancel()
    }

    private func result() throws -> String {
        if let output { return output }
        if logs.isEmpty, !errors.isEmpty { throw RunError(message: errors.joined(separator: "\n")) }
        return logs.joined(separator: "\n")
    }

    private func tearDown() {
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let text = body["message"] as? String ?? ""
        switch type {
        case "console":
            if body["level"] as? String == "error" { errors.append(text) } else { logs.append(text) }
        case "error":
            var line = text
            if let source = body["source"] as? String, !source.isEmpty,
               let number = (body["line"] as? NSNumber)?.intValue, number > 0 {
                line += " (\(URL(string: source)?.lastPathComponent ?? source):\(number))"
            }
            errors.append(line)
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume()
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loaded?.resume(throwing: error)
        loaded = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loaded?.resume(throwing: error)
        loaded = nil
    }
}
