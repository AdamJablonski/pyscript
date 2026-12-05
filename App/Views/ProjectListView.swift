import SwiftUI

struct ProjectListView: View {
    @EnvironmentObject private var store: ProjectStore
    @State private var showingNew = false
    @State private var newName = ""
    @State private var errorMessage: String?
    @State private var showingSettings = false

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.projects) { project in
                    NavigationLink(value: project) {
                        Label(project.name, systemImage: "folder")
                    }
                }
                .onDelete { offsets in
                    for index in offsets {
                        do { try store.delete(store.projects[index]) } catch { errorMessage = error.localizedDescription }
                    }
                }
            }
            .overlay {
                if store.projects.isEmpty {
                    ContentUnavailableView {
                        Label("No projects yet", systemImage: "hammer")
                    } description: {
                        Text("Create a project to start building an app.")
                    } actions: {
                        Button("New project") { showingNew = true }
                            .buttonStyle(.borderedProminent)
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
                    Button { showingNew = true } label: { Label("New project", systemImage: "plus") }
                }
            }
            .refreshable { store.reload() }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .alert("New project", isPresented: $showingNew) {
                TextField("Name", text: $newName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Create") { createProject() }
                Button("Cancel", role: .cancel) { newName = "" }
            } message: {
                Text("Starts from the HTML / JavaScript template.")
            }
            .alert("Error", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func createProject() {
        defer { newName = "" }
        do {
            try store.create(name: newName)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
