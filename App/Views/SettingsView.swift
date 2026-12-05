import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var models = ModelManager.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        AISettingsView()
                    } label: {
                        LabeledContent { Text(models.currentName) } label: { Label("AI model", systemImage: "sparkles") }
                    }
                    NavigationLink {
                        PythonSettingsView()
                    } label: {
                        Label("Python", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                    NavigationLink {
                        GitSettingsView()
                    } label: {
                        Label("Git", systemImage: "arrow.triangle.branch")
                    }
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                    NavigationLink { AcknowledgementsView() } label: { Label("Acknowledgements", systemImage: "doc.text") }
                    Link(destination: URL(string: "https://github.com/AdamJablonski/pyscript/tree/cider")!) {
                        Label("Source code (MIT)", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct AcknowledgementsView: View {
    private let text: String = {
        guard let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "Notices not found." }
        return text
    }()

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}


struct PythonSettingsView: View {
    @State private var available = RuntimeStore.shared.isCoreAvailable
    @State private var sizeBytes = RuntimeStore.shared.cachedSizeBytes()
    @State private var progress: Double?
    @State private var errorMessage: String?
    @State private var packageProgress: [String: Double] = [:]
    @State private var availablePackages: Set<String> = []

    var body: some View {
        Form {
            Section {
                LabeledContent("Pyodide", value: RuntimeStore.pyodideVersion)
                LabeledContent("Status", value: available ? "Ready for offline use" : "Downloads when first used")
                LabeledContent("Space used", value: ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file))
                if let progress {
                    ProgressView(value: progress)
                } else if !available {
                    Button { Task { await download() } } label: { Label("Download for offline use (~13 MB)", systemImage: "arrow.down.circle") }
                }
                if sizeBytes > 0 {
                    Button("Delete downloaded files", role: .destructive) {
                        Task {
                            try? await RuntimeStore.shared.clear()
                            refresh()
                        }
                    }
                }
                if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(.red) }
            } footer: {
                Text("Python apps run with Pyodide (MPL-2.0), downloaded unmodified from the official CDN. Packages such as numpy download the first time an app imports them and are kept for offline use.")
            }

            Section {
                ForEach(RuntimeStore.offlinePackages, id: \.name) { package in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(package.title)
                            Text("about \(package.approxMB) MB with dependencies").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let value = packageProgress[package.name] {
                            ProgressView(value: value).frame(width: 80)
                        } else if availablePackages.contains(package.name) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                .accessibilityLabel("Downloaded")
                        } else {
                            Button("Download") { Task { await downloadPackage(package.name) } }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                if !availablePackages.isEmpty {
                    Button("Delete downloaded packages", role: .destructive) {
                        Task {
                            try? await RuntimeStore.shared.removePackages()
                            refresh()
                        }
                    }
                }
            } header: {
                Text("Packages for offline use")
            } footer: {
                Text("Apps can list packages in requirements.txt (one per line). Packages Pyodide builds are kept offline; pure-Python packages from PyPI, or .whl files in the project, install with micropip and need a connection unless the .whl is in the project. Downloads are checked against Pyodide's published SHA-256 checksums.")
            }
        }
        .onAppear(perform: refresh)
        .navigationTitle("Python")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func refresh() {
        available = RuntimeStore.shared.isCoreAvailable
        sizeBytes = RuntimeStore.shared.cachedSizeBytes()
        availablePackages = Set(RuntimeStore.offlinePackages.map(\.name).filter { RuntimeStore.shared.isPackageAvailable($0) })
    }

    private func downloadPackage(_ name: String) async {
        packageProgress[name] = 0
        errorMessage = nil
        do {
            try await RuntimeStore.shared.prefetchPackages([name]) { value in
                Task { @MainActor in packageProgress[name] = value }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        packageProgress[name] = nil
        refresh()
    }

    private func download() async {
        progress = 0
        errorMessage = nil
        do {
            try await RuntimeStore.shared.prefetchCore { value in
                Task { @MainActor in progress = value }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        progress = nil
        refresh()
    }
}
