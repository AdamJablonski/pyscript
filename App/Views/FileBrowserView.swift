import SwiftUI

/// Project file tree with create / rename / delete.
struct FileBrowserView: View {
    @ObservedObject var workspace: ProjectWorkspace
    var onOpen: (String) -> Void = { _ in }

    @State private var prompt: Prompt?
    @State private var input = ""

    enum Prompt: Identifiable {
        case newFile(folder: String)
        case newFolder(folder: String)
        case rename(path: String)

        var id: String {
            switch self {
            case .newFile(let f): return "file:\(f)"
            case .newFolder(let f): return "folder:\(f)"
            case .rename(let p): return "rename:\(p)"
            }
        }

        var title: String {
            switch self {
            case .newFile: return "New file"
            case .newFolder: return "New folder"
            case .rename: return "Rename"
            }
        }
    }

    var body: some View {
        List {
            OutlineGroup(FileNode.tree(files: workspace.files, directories: workspace.directories),
                         children: \.children) { node in
                row(node)
            }
        }
        .listStyle(.sidebar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { ask(.newFile(folder: "")) } label: { Label("New file", systemImage: "doc.badge.plus") }
                    Button { ask(.newFolder(folder: "")) } label: { Label("New folder", systemImage: "folder.badge.plus") }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
        }
        .refreshable { workspace.reloadFiles() }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }),
               presenting: prompt) { p in
            TextField("Name", text: $input)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("OK") { commit(p) }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func row(_ node: FileNode) -> some View {
        let label = Label(node.name, systemImage: icon(for: node))
            .foregroundStyle(node.path == workspace.openFile ? Color.accentColor : Color.primary)
        Group {
            if node.isDirectory {
                label
            } else {
                Button {
                    workspace.open(node.path)
                    onOpen(node.path)
                } label: { label }
            }
        }
        .contextMenu {
            if node.isDirectory {
                Button { ask(.newFile(folder: node.path)) } label: { Label("New file here", systemImage: "doc.badge.plus") }
                Button { ask(.newFolder(folder: node.path)) } label: { Label("New folder here", systemImage: "folder.badge.plus") }
            }
            Button { ask(.rename(path: node.path), prefill: node.path) } label: { Label("Rename / move", systemImage: "pencil") }
            Button(role: .destructive) { workspace.delete(node.path) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func icon(for node: FileNode) -> String {
        if node.isDirectory { return "folder" }
        switch (node.name as NSString).pathExtension.lowercased() {
        case "html", "htm": return "globe"
        case "js", "mjs", "ts", "jsx", "tsx": return "curlybraces"
        case "css": return "paintbrush"
        case "py": return "chevron.left.forwardslash.chevron.right"
        case "json", "webmanifest": return "doc.text.magnifyingglass"
        case "md", "txt": return "doc.plaintext"
        case "png", "jpg", "jpeg", "gif", "webp", "svg": return "photo"
        default: return "doc"
        }
    }

    private func ask(_ p: Prompt, prefill: String = "") {
        input = prefill
        prompt = p
    }

    private func commit(_ p: Prompt) {
        let name = input.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        switch p {
        case .newFile(let folder):
            let path = folder.isEmpty ? name : "\(folder)/\(name)"
            workspace.createFile(path)
            onOpen(path)
        case .newFolder(let folder):
            workspace.createFolder(folder.isEmpty ? name : "\(folder)/\(name)")
        case .rename(let path):
            workspace.rename(path, to: name)
        }
    }
}
