import SwiftUI

struct ProjectWorkspaceView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case code = "Code"
        case run = "Run"
        var id: String { rawValue }
    }

    @StateObject private var workspace: ProjectWorkspace
    @StateObject private var session = RunSession()
    @State private var mode: Mode = .code
    @State private var showingNewFile = false
    @State private var newFileName = ""

    init(project: Project) {
        _workspace = StateObject(wrappedValue: ProjectWorkspace(project: project))
    }

    var body: some View {
        Group {
            switch mode {
            case .code:
                CodeEditorView(text: $workspace.text)
                    .overlay {
                        if workspace.openFile == nil {
                            ContentUnavailableView("No file open", systemImage: "doc.text",
                                                   description: Text("Pick or create a file."))
                        }
                    }
            case .run:
                RunPane(projectRoot: workspace.project.url, session: session)
            }
        }
        .navigationTitle(workspace.project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 200)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if mode == .code {
                    fileMenu
                    Button { workspace.save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                        .disabled(!workspace.isDirty)
                }
                Button { run() } label: { Label("Run", systemImage: "play.fill") }
            }
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .run { workspace.save() }
        }
        .onDisappear { workspace.save() }
        .alert("New file", isPresented: $showingNewFile) {
            TextField("path/name.js", text: $newFileName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Create") {
                workspace.createFile(newFileName)
                newFileName = ""
            }
            Button("Cancel", role: .cancel) { newFileName = "" }
        }
        .alert("Error", isPresented: Binding(get: { workspace.lastError != nil },
                                             set: { if !$0 { workspace.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(workspace.lastError ?? "")
        }
    }

    private var fileMenu: some View {
        Menu {
            Section("Files") {
                ForEach(workspace.files, id: \.self) { file in
                    Button {
                        workspace.open(file)
                    } label: {
                        if file == workspace.openFile {
                            Label(file, systemImage: "checkmark")
                        } else {
                            Text(file)
                        }
                    }
                }
            }
            Button { showingNewFile = true } label: { Label("New file…", systemImage: "doc.badge.plus") }
            if let open = workspace.openFile {
                Button(role: .destructive) { workspace.deleteFile(open) } label: {
                    Label("Delete \(open)", systemImage: "trash")
                }
            }
        } label: {
            Label(fileTitle, systemImage: "doc.text")
                .labelStyle(.titleAndIcon)
        }
    }

    private var fileTitle: String {
        guard let open = workspace.openFile else { return "Files" }
        return workspace.isDirty ? "\(open) •" : open
    }

    private func run() {
        workspace.save()
        session.restart()
        mode = .run
    }
}

private struct RunPane: View {
    let projectRoot: URL
    @ObservedObject var session: RunSession
    @State private var consoleExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            RunnerWebView(projectRoot: projectRoot, session: session)
            Divider()
            ConsoleView(session: session, expanded: $consoleExpanded)
                .frame(height: consoleExpanded ? 200 : 44)
        }
    }
}
