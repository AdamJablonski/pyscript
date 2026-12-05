import SwiftUI
import WebKit

/// CodeMirror 6 hosted in a WKWebView (`WebRuntime/editor/`).
///
/// - `documentVersion` changes → the whole document is reloaded (`setDoc`, history reset).
/// - `text` changes from Swift (AI edits, file writes) → `replaceDoc` (undoable).
/// - Edits in the editor update `text` through the binding.
struct CodeEditorView: UIViewRepresentable {
    @Binding var text: String
    var fileName: String?
    var documentVersion: Int
    var jumpRequest: ProjectWorkspace.JumpRequest?
    var fontSize: Double = 14

    static let editorURL = Bundle.main.url(forResource: "editor", withExtension: "html", subdirectory: "WebRuntime/editor")

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(WeakScriptMessageHandler(context.coordinator), name: "editor")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.isScrollEnabled = false // CodeMirror scrolls itself
        webView.isInspectable = true
        context.coordinator.webView = webView
        if let url = Self.editorURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let c = context.coordinator
        c.text = $text
        c.sync(text: text, fileName: fileName ?? "", documentVersion: documentVersion,
               jump: jumpRequest, fontSize: fontSize)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "editor")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        var text: Binding<String>
        weak var webView: WKWebView?

        private var isReady = false
        private var loadedVersion: Int?
        private var editorText = ""
        private var lastJump: UUID?
        private var lastFontSize: Double?
        private var pending: (text: String, fileName: String, version: Int,
                              jump: ProjectWorkspace.JumpRequest?, fontSize: Double)?

        init(text: Binding<String>) {
            self.text = text
        }

        func sync(text: String, fileName: String, documentVersion: Int,
                  jump: ProjectWorkspace.JumpRequest?, fontSize: Double) {
            guard isReady else {
                pending = (text, fileName, documentVersion, jump, fontSize)
                return
            }
            if lastFontSize != fontSize {
                lastFontSize = fontSize
                call("ciderEditor.setFontSize(px)", ["px": fontSize])
            }
            if loadedVersion != documentVersion {
                loadedVersion = documentVersion
                editorText = text
                call("ciderEditor.setDoc(text, name)", ["text": text, "name": fileName])
            } else if text != editorText {
                editorText = text
                call("ciderEditor.replaceDoc(text)", ["text": text])
            }
            if let jump, jump.id != lastJump {
                lastJump = jump.id
                call("ciderEditor.goToLine(line)", ["line": jump.line])
            }
        }

        private func call(_ body: String, _ arguments: [String: Any]) {
            webView?.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page) { result in
                if case .failure(let error) = result {
                    print("Editor JS error: \(error)")
                }
            }
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                isReady = true
                if let p = pending {
                    pending = nil
                    sync(text: p.text, fileName: p.fileName, documentVersion: p.version, jump: p.jump, fontSize: p.fontSize)
                }
            case "change":
                guard let newText = body["text"] as? String else { return }
                editorText = newText
                if text.wrappedValue != newText {
                    text.wrappedValue = newText
                }
            default:
                break
            }
        }
    }
}
