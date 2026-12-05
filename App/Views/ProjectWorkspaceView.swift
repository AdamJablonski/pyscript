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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("editorFontSize") private var fontSize = 14.0
    @State private var mode: Mode = .code
    @State private var showingFiles = false
    @State private var showingSidebar = true

    init(project: Project) {
        _workspace = StateObject(wrappedValue: ProjectWorkspace(project: project))
    }

    private var isWide: Bool { sizeClass == .regular }
    private var availableModes: [Mode] { isWide ? Mode.allCases : [.code, .run] }

    var body: some View {
        HStack(spacing: 0) {
            if isWide && showingSidebar && mode != .run {
                NavigationStack {
                    FileBrowserView(workspace: workspace)
                        .navigationTitle("Files")
                        .navigationBarTitleDisplayMode(.inline)
                }
                .frame(width: 260)
                Divider()
            }
            content
        }
        .navigationTitle(workspace.project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .inspector(isPresented: $showingAssistant) {
            NavigationStack {
                AssistantView(assistant: assistant, workspace: workspace, session: session)
            }
            .inspectorColumnWidth(min: 320, ideal: 380, max: 520)
            .presentationDetents([.medium, .large])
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
        .onDisappear { workspace.save() }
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
                       fontSize: fontSize)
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
            .frame(maxWidth: isWide ? 260 : 160)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if mode != .run {
                Button {
                    if isWide { withAnimation { showingSidebar.toggle() } } else { showingFiles = true }
                } label: {
                    Label(fileTitle, systemImage: "sidebar.left")
                }
                Menu {
                    Button { fontSize = min(fontSize + 1, 28) } label: { Label("Larger text", systemImage: "textformat.size.larger") }
                    Button { fontSize = max(fontSize - 1, 9) } label: { Label("Smaller text", systemImage: "textformat.size.smaller") }
                    Button { workspace.save() } label: { Label("Save now", systemImage: "square.and.arrow.down") }
                        .disabled(!workspace.isDirty)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
            }
            Button { showingAssistant.toggle() } label: { Label("Assistant", systemImage: "sparkles") }
            Button { run() } label: { Label("Run", systemImage: "play.fill") }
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
