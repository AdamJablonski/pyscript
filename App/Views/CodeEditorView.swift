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
    /// Project file paths, offered as completions inside strings.
    var projectFiles: [String] = []
    /// A new value formats the open document.
    var formatRequest: UUID?
    var onFormatError: (String) -> Void = { _ in }
    /// Distraction-free writing: no gutters, a centred column, Markdown keys.
    var focusMode = false

    /// Files the editor can format (Prettier, or tidying for Python). Matches format.js.
    nonisolated static let formattableExtensions: Set<String> = [
        "js", "mjs", "cjs", "jsx", "ts", "tsx", "json", "webmanifest", "html", "htm", "svg", "xml",
        "css", "scss", "less", "md", "markdown", "py",
    ]
    nonisolated static func canFormat(_ fileName: String) -> Bool {
        formattableExtensions.contains((fileName as NSString).pathExtension.lowercased())
    }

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
        c.onFormatError = onFormatError
        c.sync(text: text, fileName: fileName ?? "", documentVersion: documentVersion,
               jump: jumpRequest, fontSize: fontSize, projectFiles: projectFiles, format: formatRequest,
               focus: focusMode)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "editor")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        var text: Binding<String>
        var onFormatError: (String) -> Void = { _ in }
        weak var webView: WKWebView?

        private var isReady = false
        private var loadedVersion: Int?
        private var editorText = ""
        private var lastJump: UUID?
        private var lastFontSize: Double?
        private var lastProjectFiles: [String]?
        private var lastFocus: Bool?
        /// The first format request seen is the one already handled (or none), not a new one.
        private var lastFormat: UUID??
        private var pending: (text: String, fileName: String, version: Int,
                              jump: ProjectWorkspace.JumpRequest?, fontSize: Double,
                              projectFiles: [String], format: UUID?, focus: Bool)?

        init(text: Binding<String>) {
            self.text = text
        }

        func sync(text: String, fileName: String, documentVersion: Int,
                  jump: ProjectWorkspace.JumpRequest?, fontSize: Double,
                  projectFiles: [String] = [], format: UUID? = nil, focus: Bool = false) {
            if lastFormat == nil { lastFormat = .some(format) }
            guard isReady else {
                pending = (text, fileName, documentVersion, jump, fontSize, projectFiles, format, focus)
                return
            }
            if lastFocus != focus {
                lastFocus = focus
                call("ciderEditor.setFocus(on)", ["on": focus])
            }
            if lastProjectFiles != projectFiles {
                lastProjectFiles = projectFiles
                call("ciderEditor.setProjectFiles(files)", ["files": projectFiles])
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
            if let format, lastFormat != .some(format) {
                lastFormat = .some(format)
                call("ciderEditor.format()", [:])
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
                    sync(text: p.text, fileName: p.fileName, documentVersion: p.version, jump: p.jump,
                         fontSize: p.fontSize, projectFiles: p.projectFiles, format: p.format, focus: p.focus)
                }
            case "change":
                guard let newText = body["text"] as? String else { return }
                editorText = newText
                if text.wrappedValue != newText {
                    text.wrappedValue = newText
                }
            case "formatError":
                onFormatError(body["message"] as? String ?? "Unknown error")
            default:
                break
            }
        }
    }
}
