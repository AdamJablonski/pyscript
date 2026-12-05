import SwiftUI

struct ProjectListView: View {
    @EnvironmentObject private var store: ProjectStore
    @EnvironmentObject private var router: AppRouter
    @State private var showingNew = false
    @State private var showingSettings = false
    @State private var showingClone = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack(path: $router.path) {
            List {
                ForEach(store.projects) { project in
                    NavigationLink(value: project) {
                        Label(project.name, systemImage: icon(for: project))
                    }
                    .accessibilityIdentifier("project.\(project.name)")
                    .contextMenu {
                        Button { router.open(project, run: true) } label: { Label("Run", systemImage: "play.fill") }
                        Button(role: .destructive) { delete(project) } label: { Label("Delete", systemImage: "trash") }
                    }
                }
                .onDelete { offsets in
                    offsets.map { store.projects[$0] }.forEach(delete)
                }
            }
            .overlay {
                if store.projects.isEmpty {
                    ContentUnavailableView {
                        Label("No projects yet", systemImage: "hammer")
                    } description: {
                        Text("Create a project or clone one from GitHub to start building an app.")
                    } actions: {
                        Button("New project") { showingNew = true }
                            .buttonStyle(.borderedProminent)
                        Button("Clone repository") { showingClone = true }
                    }
                }
            }
            .navigationTitle("Cider")
            .navigationDestination(for: Project.self) { project in
                ProjectWorkspaceView(project: project)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { showingNew = true } label: { Label("New project", systemImage: "doc.badge.plus") }
                        Button { showingClone = true } label: { Label("Clone repository…", systemImage: "arrow.down.doc") }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
            }
            .refreshable { store.reload() }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .sheet(isPresented: $showingClone) { CloneView().environmentObject(store) }
            .sheet(isPresented: $showingNew) {
                NewProjectView { project in router.open(project) }
                    .environmentObject(store)
            }
            .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func icon(for project: Project) -> String {
        FileManager.default.fileExists(atPath: project.url.appendingPathComponent("main.py").path)
            ? "chevron.left.forwardslash.chevron.right" : "folder"
    }

    private func delete(_ project: Project) {
        do { try store.delete(project) } catch { errorMessage = error.localizedDescription }
    }
}

struct NewProjectView: View {
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    var onCreate: (Project) -> Void
    @State private var name = ""
    @State private var template = ProjectTemplate.all[0]
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                }
                Section("Template") {
                    Picker("Template", selection: $template) {
                        ForEach(ProjectTemplate.all) { item in
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                    Text(item.summary).font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: item.systemImage)
                            }
                            .tag(item)
                            .accessibilityIdentifier("template.\(item.id)")
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            .navigationTitle("New project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }.disabled(!ProjectStore.isValidName(name))
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func create() {
        do {
            let project = try store.create(name: name, template: template)
            dismiss()
            onCreate(project)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
