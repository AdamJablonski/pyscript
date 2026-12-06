import SwiftUI

struct ProjectWorkspaceView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case code = "Code"
        case split = "Split"
        case run = "Run"
        var id: String { rawValue }
    }

    @StateObject private var workspace: ProjectWorkspace
    @StateObject private var session = RunSession()
    @StateObject private var assistant = AssistantViewModel()
    @State private var showingAssistant = false
    @State private var showingGit = false
    @State private var exportURL: URL?
    @EnvironmentObject private var router: AppRouter
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("editorFontSize") private var fontSize = 14.0
    @State private var mode: Mode = .code
    @State private var showingFiles = false
    @State private var showingSidebar = true
    /// Distraction-free writing: only the text, no toolbars, sidebar or status bar.
    @State private var focusMode = false

    init(project: Project) {
        _workspace = StateObject(wrappedValue: ProjectWorkspace(project: project))
    }

    private var isWide: Bool { sizeClass == .regular }
    private var availableModes: [Mode] { isWide ? Mode.allCases : [.code, .run] }

    var body: some View {
        HStack(spacing: 0) {
            if isWide && showingSidebar && mode != .run && !focusMode {
                NavigationStack {
                    FileBrowserView(workspace: workspace)
                        .navigationTitle("Files")
                        .navigationBarTitleDisplayMode(.inline)
                }
                .frame(width: 260)
                Divider()
            }
            // Focus mode keeps the same editor (mode is .code), so the cursor and undo survive.
            content
                .overlay(alignment: .topTrailing) {
                    if focusMode {
                        FocusModeBar(words: ProjectWorkspace.wordCount(workspace.text)) { setFocus(false) }
                    }
                }
        }
        .navigationTitle(workspace.project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .toolbar(focusMode ? .hidden : .automatic, for: .navigationBar)
        .statusBarHidden(focusMode)
        .persistentSystemOverlays(focusMode ? .hidden : .automatic)
        .animation(.easeInOut(duration: 0.25), value: focusMode)
        .modifier(AssistantPresentation(isWide: isWide, isPresented: $showingAssistant) {
            NavigationStack {
                AssistantView(assistant: assistant, workspace: workspace, session: session)
            }
        })
        .sheet(isPresented: $showingGit, onDismiss: { workspace.reloadFiles() }) {
            NavigationStack { GitView(workspace: workspace) }
        }
        .sheet(isPresented: $showingFiles) {
            NavigationStack {
                FileBrowserView(workspace: workspace) { _ in showingFiles = false }
                    .navigationTitle("Files")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { showingFiles = false } }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: mode) { _, newMode in
            if newMode != .code {
                workspace.save()
                session.restart()
            }
        }
        .onChange(of: workspace.saveRevision) { _, _ in
            // Live preview: re-run after each (auto)save while the preview is visible.
            if mode == .split { session.restart() }
        }
        .onChange(of: isWide) { _, wide in
            if !wide && mode == .split { mode = .code }
        }
        .onDisappear {
            UITestSupport.log("workspace disappear \(workspace.project.name)")
            workspace.save()
        }
        .onAppear {
            UITestSupport.log("workspace appear \(workspace.project.name)")
            router.noteRecent(workspace.project.name)
            if router.runOnOpen == workspace.project.name {
                router.runOnOpen = nil
                run()
            }
        }
        .sheet(item: Binding(get: { exportURL.map(ExportItem.init) }, set: { if $0 == nil { exportURL = nil } })) { item in
            ActivityView(items: [item.url])
        }
        .alert("Error", isPresented: Binding(get: { workspace.lastError != nil },
                                             set: { if !$0 { workspace.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(workspace.lastError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .code:
            editor
        case .split:
            HStack(spacing: 0) {
                editor
                Divider()
                RunPane(projectRoot: workspace.project.url, session: session, onSelectLocation: jump, onFix: fixWithAI)
            }
        case .run:
            RunPane(projectRoot: workspace.project.url, session: session, onSelectLocation: jump, onFix: fixWithAI)
        }
    }

    private var editor: some View {
        CodeEditorView(text: $workspace.text,
                       fileName: workspace.openFile,
                       documentVersion: workspace.documentVersion,
                       jumpRequest: workspace.jumpRequest,
                       fontSize: fontSize,
                       projectFiles: workspace.files,
                       formatRequest: workspace.formatRequest,
                       onFormatError: { workspace.lastError = "Couldn't format: \($0)" },
                       focusMode: focusMode)
            .overlay {
                if workspace.openFile == nil {
                    ContentUnavailableView("No file open", systemImage: "doc.text",
                                           description: Text("Pick or create a file."))
                }
            }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Mode", selection: $mode) {
                ForEach(availableModes) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()   // keep "Code" / "Run" readable in a crowded toolbar
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if mode != .run {
                Button {
                    if isWide { withAnimation { showingSidebar.toggle() } } else { showingFiles = true }
                } label: {
                    Label(fileTitle, systemImage: "sidebar.left")
                }
                .accessibilityIdentifier("files-button")
                Menu {
                    Button { workspace.save(); showingGit = true } label: { Label("Git…", systemImage: "arrow.triangle.branch") }
                    Menu {
                        Button { export(pwa: false) } label: { Label("Project (.zip)", systemImage: "doc.zipper") }
                        Button { export(pwa: true) } label: { Label("Web app / PWA (.zip)", systemImage: "globe") }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    Divider()
                    Button { setFocus(true) } label: {
                        Label("Focus mode", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(workspace.openFile == nil)
                    Button { workspace.formatRequest = UUID() } label: { Label("Format document", systemImage: "text.alignleft") }
                        .disabled(workspace.openFile.map(CodeEditorView.canFormat) != true)
                    Button { fontSize = min(fontSize + 1, 28) } label: { Label("Larger text", systemImage: "textformat.size.larger") }
                    Button { fontSize = max(fontSize - 1, 9) } label: { Label("Smaller text", systemImage: "textformat.size.smaller") }
                    Button { workspace.save() } label: { Label("Save now", systemImage: "square.and.arrow.down") }
                        .disabled(!workspace.isDirty)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .accessibilityIdentifier("more-button")
            }
            Button { showingAssistant.toggle() } label: { Label("Assistant", systemImage: "sparkles") }
                .accessibilityIdentifier("assistant-button")
            Button { run() } label: { Label("Run", systemImage: "play.fill") }
                .accessibilityIdentifier("run-button")
        }
    }

    private var fileTitle: String {
        guard let open = workspace.openFile else { return "Files" }
        return workspace.isDirty ? "\(open) •" : open
    }

    private func run() {
        workspace.save()
        if mode == .code {
            mode = isWide ? .split : .run   // onChange(of: mode) starts the run
        } else {
            session.restart()
        }
    }

    private func export(pwa: Bool) {
        workspace.save()
        do {
            exportURL = pwa ? try ExportService.exportPWA(project: workspace.project)
                            : try ExportService.exportZip(project: workspace.project)
        } catch {
            workspace.lastError = error.localizedDescription
        }
    }

    private func setFocus(_ on: Bool) {
        if on {
            workspace.save()
            showingAssistant = false
            showingFiles = false
            mode = .code
        }
        focusMode = on
        UITestSupport.log("focus \(on)")
    }

    private func fixWithAI() {
        showingAssistant = true
        assistant.send(ContextBuilder.fixRequest(for: session.errors), workspace: workspace, errors: session.errors)
    }

    /// Opens "file:line:column" from the console in the editor.
    private func jump(to location: String) {
        let parts = location.split(separator: ":")
        guard parts.count >= 2, let line = Int(parts[parts.count - 2]) else { return }
        let file = parts.dropLast(2).joined(separator: ":")
        workspace.jump(toLine: line, in: file.isEmpty ? nil : file)
        if mode == .run { mode = isWide ? .split : .code }
    }
}

/// Focus mode's only controls: a word count and a way back, kept faint so they don't distract.
private struct FocusModeBar: View {
    let words: Int
    let exit: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(words == 1 ? "1 word" : "\(words) words")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("focus-word-count")
            Button(action: exit) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .background(.thinMaterial, in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.escape, modifiers: [])
            .accessibilityLabel("Leave focus mode")
            .accessibilityIdentifier("focus-exit")
        }
        .padding(.top, 10)
        .padding(.trailing, 14)
        .opacity(0.7)
    }
}

/// The assistant: a side inspector on iPad, a sheet on iPhone. (`.inspector` on a view pushed
/// onto a NavigationStack made iPhone pop straight back to the project list.)
private struct AssistantPresentation<Panel: View>: ViewModifier {
    let isWide: Bool
    @Binding var isPresented: Bool
    @ViewBuilder var panel: () -> Panel

    func body(content: Content) -> some View {
        if isWide {
            content.inspector(isPresented: $isPresented) {
                panel().inspectorColumnWidth(min: 320, ideal: 380, max: 520)
            }
        } else {
            content.sheet(isPresented: $isPresented) {
                panel()
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
        }
    }
}

struct RunPane: View {
    let projectRoot: URL
    @ObservedObject var session: RunSession
    var onSelectLocation: (String) -> Void = { _ in }
    var onFix: (() -> Void)?
    @State private var consoleExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            RunnerWebView(projectRoot: projectRoot, session: session)
            Divider()
            ConsoleView(session: session, expanded: $consoleExpanded, onSelectLocation: onSelectLocation, onFix: onFix)
                .frame(height: consoleExpanded ? 200 : 44)
        }
    }
}


private struct ExportItem: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// UIActivityViewController for sharing files.
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
