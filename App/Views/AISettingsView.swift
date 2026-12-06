import SwiftUI

struct AISettingsView: View {
    @ObservedObject private var models = ModelManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = Keychain.get(RemoteSettings.keychainAccount) ?? ""
    @State private var customRepo = ""
    @AppStorage(AgentMode.defaultsKey) private var toolMode = AgentMode.auto.rawValue

    var body: some View {
        Form {
            if let crashed = models.crashedWhileLoading {
                Section {
                    Label("Cider closed while loading \(crashed). The model probably needs more memory than this device has. Try a smaller one, such as Qwen3 1.7B.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Dismiss") { models.crashedWhileLoading = nil }
                }
            }
            Section {
                ForEach(models.allEntries) { entry in
                    ModelRow(entry: entry, models: models)
                }
                HStack {
                    TextField("mlx-community/…", text: $customRepo)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Add") { models.addCustom(repo: customRepo); customRepo = "" }
                        .disabled(customRepo.split(separator: "/").count != 2)
                }
            } header: {
                Text("On-device models")
            } footer: {
                Text("Models download from Hugging Face and stay on this device. Each has its own license. This device has \(String(format: "%.0f", ModelManager.physicalMemoryGB.rounded())) GB of memory" + memoryNote + "." + (MLXProvider.isSupported ? "" : " Local models need a real iPhone or iPad."))
            }

            Section {
                Picker("Use tools", selection: $toolMode) {
                    ForEach(AgentMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text("Assistant tools")
            } footer: {
                Text("With tools, the assistant reads and searches files, proposes edits and runs the project or code snippets to check its work, over several steps. You still review every edit. Automatic uses tools with cloud models only: small on-device models are less reliable at it.")
            }

            Section("Built-in") {
                choiceRow(.apple, title: "Apple Intelligence",
                          subtitle: FoundationModelsProvider.isAvailable ? "Small built-in model, no download" : "Not available on this device",
                          enabled: FoundationModelsProvider.isAvailable)
                choiceRow(.mock, title: "Mock model", subtitle: "For testing the app without a model", enabled: true)
            }

            Section {
                choiceRow(.remote, title: "Cloud model", subtitle: "Uses your own API key; sends code to the provider",
                          enabled: !models.remoteSettings.model.isEmpty && !apiKey.isEmpty)
                Picker("API type", selection: $models.remoteSettings.kind) {
                    ForEach(RemoteProvider.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                TextField("Base URL", text: $models.remoteSettings.baseURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("Model name", text: $models.remoteSettings.model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("API key", text: $apiKey)
                    .onChange(of: apiKey) { _, key in Keychain.set(key, for: RemoteSettings.keychainAccount) }
            } header: {
                Text("Cloud (optional)")
            } footer: {
                Text("Off unless you select it. The key is stored in the Keychain on this device only.")
            }
        }
        .navigationTitle("AI")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .onAppear { models.refreshStates() }
    }

    private func choiceRow(_ choice: ProviderChoice, title: String, subtitle: String, enabled: Bool) -> some View {
        Button {
            models.choice = choice
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(title).foregroundStyle(enabled ? Color.primary : Color.secondary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if models.choice == choice { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
        .disabled(!enabled)
    }
}

private extension AISettingsView {
    var memoryNote: String {
        let free = DeviceProfile.availableMemoryBytes
        guard free > 0 else { return "" }
        return String(format: "; Cider can use about %.1f GB right now", Double(free) / 1_073_741_824)
    }
}

private struct ModelRow: View {
    let entry: ModelCatalog.Entry
    @ObservedObject var models: ModelManager

    var body: some View {
        let state = models.state(entry)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.name).font(.body.weight(.medium))
                        if models.recommendedRepo == entry.repo {
                            Text("Recommended").font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                        }
                    }
                    Text(details).font(.caption).foregroundStyle(.secondary)
                    if let url = URL(string: entry.licenseURL) {
                        Link("License: \(entry.license)", destination: url).font(.caption)
                    }
                }
                Spacer()
                if models.choice == .local(repo: entry.repo) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Selected")
                }
            }
            if !entry.notes.isEmpty {
                Text(entry.notes).font(.caption2).foregroundStyle(.secondary)
            }
            if entry.minMemoryGB > ModelManager.physicalMemoryGB + 0.5 {
                Label("This device may not have enough memory for this model.", systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange)
            }
            switch state {
            case .notDownloaded:
                Button { models.download(entry) } label: { Label("Download", systemImage: "arrow.down.circle") }
            case .downloading(let progress):
                HStack {
                    ProgressView(value: progress)
                    Text("\(Int(progress * 100))%").font(.caption.monospacedDigit())
                    Button("Cancel") { models.cancel(entry) }.font(.caption)
                }
            case .downloaded:
                HStack {
                    Button("Use") { models.choice = .local(repo: entry.repo) }
                        .disabled(models.choice == .local(repo: entry.repo))
                    Spacer()
                    Button("Delete", role: .destructive) { models.delete(entry) }
                }
            case .failed(let message):
                Text(message).font(.caption).foregroundStyle(.red)
                Button { models.download(entry) } label: { Label("Retry", systemImage: "arrow.clockwise") }
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }

    private var details: String {
        entry.approxSizeGB > 0 ? "\(entry.repo) · \(String(format: "%.1f", entry.approxSizeGB)) GB" : entry.repo
    }
}
