import SwiftUI

struct GitView: View {
    @StateObject private var git: GitViewModel
    @ObservedObject var workspace: ProjectWorkspace
    @Environment(\.dismiss) private var dismiss
    @State private var remoteInput = ""
    @State private var newBranch = ""
    @State private var showingNewBranch = false
    @State private var diffEntry: GitStatusEntry?

    init(workspace: ProjectWorkspace) {
        self.workspace = workspace
        _git = StateObject(wrappedValue: GitViewModel(root: workspace.project.url))
    }

    var body: some View {
        List {
            if !git.isRepo {
                Section {
                    Button { Task { await git.initRepo() } } label: {
                        Label("Create Git repository", systemImage: "plus.square.on.square")
                    }
                } footer: {
                    Text("Track changes to this project and sync it with GitHub or another Git host.")
                }
            } else {
                branchSection
                changesSection
                historySection
            }
        }
        .navigationTitle("Git")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .status) {
                if let busy = git.busy {
                    HStack(spacing: 6) {
                        ProgressView()
                        Text(busy).font(.caption)
                        if let p = git.progress { Text("\(Int(p * 100))%").font(.caption.monospacedDigit()) }
                    }
                }
            }
        }
        .task { workspace.save(); await git.refresh() }
        .refreshable { await git.refresh() }
        .alert("Git", isPresented: Binding(get: { git.errorMessage != nil }, set: { if !$0 { git.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(git.errorMessage ?? "") }
        .alert("New branch", isPresented: $showingNewBranch) {
            TextField("Name", text: $newBranch).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Create") { Task { await git.createBranch(newBranch); newBranch = "" } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $diffEntry) { entry in
            NavigationStack { FileDiffSheet(entry: entry, git: git, workspace: workspace) }
        }
        .onChange(of: git.history.first?.oid) { _, _ in workspace.reloadFiles() }
        .disabled(git.busy != nil)
    }

    private var branchSection: some View {
        Section {
            Menu {
                ForEach(git.info?.branches ?? [], id: \.self) { branch in
                    Button {
                        Task { await git.checkout(branch); reopen() }
                    } label: {
                        if branch == git.info?.branch { Label(branch, systemImage: "checkmark") } else { Text(branch) }
                    }
                }
                Divider()
                Button { showingNewBranch = true } label: { Label("New branch…", systemImage: "plus") }
            } label: {
                LabeledContent("Branch", value: git.info?.branch ?? "(detached)")
            }
            if let remote = git.remoteURL {
                LabeledContent("Remote") { Text(remote).font(.caption).lineLimit(1).truncationMode(.middle) }
                HStack {
                    Button { Task { await git.pull(); reopen() } } label: { Label("Pull", systemImage: "arrow.down.circle") }
                    Spacer()
                    Button { Task { await git.push() } } label: { Label("Push", systemImage: "arrow.up.circle") }
                }
                .buttonStyle(.borderless)
            } else {
                HStack {
                    TextField("https://github.com/you/repo.git", text: $remoteInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    Button("Set") { Task { await git.setRemote(remoteInput) } }
                        .disabled(!remoteInput.hasPrefix("https://"))
                }
            }
            if let notice = git.notice {
                Text(notice).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Repository")
        } footer: {
            if Keychain.get(GitCredentials.tokenAccount) == nil {
                Text("To push or use private repositories, sign in with GitHub or add a token in Settings → Git.")
            }
        }
    }

    private var changesSection: some View {
        Section {
            if git.changes.isEmpty {
                Text("No changes").foregroundStyle(.secondary)
            }
            ForEach(git.changes) { entry in
                Button { diffEntry = entry } label: {
                    HStack {
                        Text(badge(entry.status))
                            .font(.caption.monospaced().bold())
                            .foregroundStyle(color(entry.status))
                            .frame(width: 18)
                        Text(entry.path).foregroundStyle(.primary)
                    }
                }
                .swipeActions {
                    if entry.status != "untracked" {
                        Button("Discard", role: .destructive) { Task { await git.discard(entry.path); reopen() } }
                    }
                }
            }
            if !git.changes.isEmpty {
                HStack {
                    TextField("Commit message", text: $git.message, axis: .vertical)
                    Button { Task { await git.suggestMessage(workspace: workspace) } } label: {
                        Image(systemName: "sparkles")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Write message with AI")
                }
                Button { Task { await git.commit() } } label: {
                    Label("Commit all changes", systemImage: "checkmark.circle")
                }
                .disabled(git.message.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Changes (\(git.changes.count))")
        }
    }

    private var historySection: some View {
        Section("History") {
            ForEach(git.history) { commit in
                VStack(alignment: .leading, spacing: 2) {
                    Text(commit.message.trimmingCharacters(in: .whitespacesAndNewlines)).lineLimit(2)
                    Text("\(String(commit.oid.prefix(7))) · \(commit.author) · \(Date(timeIntervalSince1970: commit.timestamp).formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func reopen() {
        workspace.reloadFiles()
        if let open = workspace.openFile, workspace.files.contains(open) { workspace.open(open) }
    }

    private func badge(_ status: String) -> String {
        switch status {
        case "untracked", "added": return "A"
        case "deleted": return "D"
        default: return "M"
        }
    }

    private func color(_ status: String) -> Color {
        switch status {
        case "untracked", "added": return .green
        case "deleted": return .red
        default: return .orange
        }
    }
}

private struct FileDiffSheet: View {
    let entry: GitStatusEntry
    @ObservedObject var git: GitViewModel
    @ObservedObject var workspace: ProjectWorkspace
    @Environment(\.dismiss) private var dismiss
    @State private var diff: (before: String, after: String)?

    var body: some View {
        List {
            if let diff {
                DiffView(before: diff.before, after: diff.after)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(entry.path)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task { diff = await git.diff(for: entry, workspace: workspace) }
    }
}

/// Clone a repository into a new project.
struct CloneView: View {
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var name = ""
    @State private var branch = ""
    @State private var busy = false
    @State private var progressText = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://github.com/you/repo.git", text: $url)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .onChange(of: url) { _, value in
                            if name.isEmpty || name == ProjectStore.suggestedName(forRepoURL: String(value.dropLast())) {
                                name = ProjectStore.suggestedName(forRepoURL: value)
                            }
                        }
                    TextField("Project name", text: $name)
                    TextField("Branch (optional)", text: $branch)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    Text("Clones the latest 50 commits over HTTPS. Private repositories need you to sign in (Settings → Git).")
                }
                if busy {
                    Section { HStack { ProgressView(); Text(progressText.isEmpty ? "Cloning…" : progressText) } }
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red).font(.footnote) }
                }
            }
            .navigationTitle("Clone repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Clone") { Task { await clone() } }
                        .disabled(busy || !url.hasPrefix("https://") || !ProjectStore.isValidName(name))
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func clone() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let project = try store.createEmpty(name: name)
            let service = GitService(root: project.url)
            service.onProgress = { phase, fraction in
                progressText = fraction.map { "\(phase) \(Int($0 * 100))%" } ?? phase
            }
            do {
                try await service.clone(url: url.trimmingCharacters(in: .whitespaces), ref: branch.isEmpty ? nil : branch)
            } catch {
                try? store.delete(project)
                throw error
            }
            store.reload()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
