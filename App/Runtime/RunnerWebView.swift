import SwiftUI
import WebKit

/// Runs a project in a fresh WKWebView. A new `RunSession.runID` creates a new web view.
struct RunnerWebView: UIViewRepresentable {
    let projectRoot: URL
    @ObservedObject var session: RunSession

    static let bridgeScript: String = {
        guard let url = Bundle.main.url(forResource: "cider-bridge", withExtension: "js", subdirectory: "WebRuntime"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("WebRuntime/cider-bridge.js missing from bundle")
            return ""
        }
        return source
    }()

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .systemBackground
        context.coordinator.attach(to: container, projectRoot: projectRoot, runID: session.runID)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        context.coordinator.attach(to: container, projectRoot: projectRoot, runID: session.runID)
    }

    static func dismantleUIView(_ container: UIView, coordinator: Coordinator) {
        coordinator.tearDown()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let session: RunSession
        private var webView: WKWebView?
        private var currentRunID: UUID?

        init(session: RunSession) {
            self.session = session
        }

        func attach(to container: UIView, projectRoot: URL, runID: UUID) {
            guard runID != currentRunID else { return }
            currentRunID = runID
            tearDown()

            let config = WKWebViewConfiguration()
            config.setURLSchemeHandler(ProjectSchemeHandler(projectRoot: projectRoot),
                                       forURLScheme: ProjectSchemeHandler.scheme)
            // Each run gets fresh, non-persistent storage.
            config.websiteDataStore = .nonPersistent()
            config.allowsInlineMediaPlayback = true
            let controller = config.userContentController
            controller.addUserScript(WKUserScript(source: RunnerWebView.bridgeScript,
                                                  injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false))
            controller.add(WeakScriptMessageHandler(self), name: "cider")

            let webView = WKWebView(frame: container.bounds, configuration: config)
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            webView.navigationDelegate = self
            webView.isInspectable = true
            container.addSubview(webView)
            self.webView = webView

            session.append(ConsoleEntry(level: .system, message: "▶︎ Run started"))
            webView.load(URLRequest(url: ProjectSchemeHandler.entryURL))
        }

        func tearDown() {
            guard let webView else { return }
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "cider")
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.removeFromSuperview()
            self.webView = nil
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            session.handle(message: message.body)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            session.append(ConsoleEntry(level: .error, message: "Navigation failed: \(error.localizedDescription)"))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            session.append(ConsoleEntry(level: .error, message: "Load failed: \(error.localizedDescription)"))
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            session.append(ConsoleEntry(level: .error, message: "The app's web process stopped (out of memory?)."))
        }
    }
}

/// WKUserContentController retains its handlers; this breaks the cycle.
@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
