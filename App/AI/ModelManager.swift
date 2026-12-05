import Foundation
import UIKit

/// Models offered for download. Weights are never bundled with the app.
enum ModelCatalog {
    struct Entry: Identifiable, Hashable, Codable, Sendable {
        var repo: String          // Hugging Face repo, e.g. "mlx-community/Qwen3-4B-4bit"
        var name: String
        var license: String
        var licenseURL: String
        var approxSizeGB: Double
        var minMemoryGB: Double   // physical RAM recommended
        var notes: String = ""
        var id: String { repo }
    }

    static let entries: [Entry] = [
        Entry(repo: "mlx-community/Qwen3-4B-4bit", name: "Qwen3 4B",
              license: "Apache-2.0", licenseURL: "https://huggingface.co/Qwen/Qwen3-4B/blob/main/LICENSE",
              approxSizeGB: 2.3, minMemoryGB: 6,
              notes: "Best overall quality. On 6 GB devices (iPhone 14 Pro, 15) it uses a shorter context; if Cider closes while loading it, use Qwen3 1.7B."),
        Entry(repo: "mlx-community/Phi-4-mini-instruct-4bit", name: "Phi-4 mini (3.8B)",
              license: "MIT", licenseURL: "https://huggingface.co/microsoft/Phi-4-mini-instruct/blob/main/LICENSE",
              approxSizeGB: 2.2, minMemoryGB: 8, notes: "Strong reasoning, MIT license. Its large vocabulary needs 8 GB (iPhone 15 Pro or newer)."),
        Entry(repo: "mlx-community/Qwen2.5-Coder-3B-Instruct-4bit", name: "Qwen2.5 Coder 3B",
              license: "Qwen Research (non-commercial)",
              licenseURL: "https://huggingface.co/Qwen/Qwen2.5-Coder-3B-Instruct/blob/main/LICENSE",
              approxSizeGB: 1.8, minMemoryGB: 6,
              notes: "Code-specialised and fast on 6 GB devices. Free for personal use; its license does not allow commercial use."),
        Entry(repo: "mlx-community/Qwen3-1.7B-4bit", name: "Qwen3 1.7B",
              license: "Apache-2.0", licenseURL: "https://huggingface.co/Qwen/Qwen3-1.7B/blob/main/LICENSE",
              approxSizeGB: 1.0, minMemoryGB: 6, notes: "About twice as fast, with lower quality. Safe on 6 GB devices."),
        Entry(repo: "mlx-community/Qwen2.5-Coder-1.5B-Instruct-4bit", name: "Qwen2.5 Coder 1.5B",
              license: "Apache-2.0", licenseURL: "https://huggingface.co/Qwen/Qwen2.5-Coder-1.5B-Instruct/blob/main/LICENSE",
              approxSizeGB: 0.9, minMemoryGB: 4, notes: "Small coding model for older devices."),
    ]

    /// Files needed to run an MLX model.
    static func isNeeded(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["json", "safetensors", "model", "jinja", "txt", "tiktoken"].contains(ext) && !path.contains("/")
    }
}

/// Which backend the assistant uses.
enum ProviderChoice: Codable, Hashable, Sendable {
    case local(repo: String)
    case apple
    case remote
    case mock
}

@MainActor
final class ModelManager: ObservableObject {
    static let shared = ModelManager()

    enum DownloadState: Equatable {
        case notDownloaded
        case downloading(progress: Double)
        case downloaded
        case failed(String)
    }

    @Published private(set) var states: [String: DownloadState] = [:]
    @Published private(set) var customEntries: [ModelCatalog.Entry] = []
    @Published var choice: ProviderChoice {
        didSet { persistChoice() }
    }
    @Published var remoteSettings: RemoteSettings {
        didSet { remoteSettings.save() }
    }

    let root: URL
    private var tasks: [String: Task<Void, Never>] = [:]
    private let defaults = UserDefaults.standard

    var allEntries: [ModelCatalog.Entry] { ModelCatalog.entries + customEntries }

    nonisolated static var physicalMemoryGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    /// The model to suggest on this device (largest one that should fit).
    var recommendedRepo: String? {
        DeviceProfile.current.recommendedRepo(in: ModelCatalog.entries, memoryGB: Self.physicalMemoryGB)
    }

    /// Set while a local model loads; still set at the next launch means iOS ended the app
    /// during loading, almost always because the model was too large.
    nonisolated static let loadingMarkerKey = "ai.loadingModel"

    /// The model that was loading when the app last closed unexpectedly.
    @Published var crashedWhileLoading: String?

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Models", isDirectory: true)
        self.root = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableBase = base
        try? mutableBase.setResourceValues(values)

        remoteSettings = RemoteSettings.load()
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "ai.customModels"),
           let custom = try? JSONDecoder().decode([ModelCatalog.Entry].self, from: data) {
            customEntries = custom
        }
        if let data = defaults.data(forKey: "ai.choice"),
           let saved = try? JSONDecoder().decode(ProviderChoice.self, from: data) {
            choice = saved
        } else {
            choice = FoundationModelsProvider.isAvailable ? .apple : .mock
        }
        crashedWhileLoading = defaults.string(forKey: Self.loadingMarkerKey)
        defaults.removeObject(forKey: Self.loadingMarkerKey)
        refreshStates()
    }

    private func persistChoice() {
        if let data = try? JSONEncoder().encode(choice) { defaults.set(data, forKey: "ai.choice") }
    }

    func directory(for entry: ModelCatalog.Entry) -> URL {
        root.appendingPathComponent(entry.repo.replacingOccurrences(of: "/", with: "--"), isDirectory: true)
    }

    private func completeMarker(for entry: ModelCatalog.Entry) -> URL {
        directory(for: entry).appendingPathComponent(".complete")
    }

    func refreshStates() {
        for entry in allEntries where tasks[entry.id] == nil {
            states[entry.id] = FileManager.default.fileExists(atPath: completeMarker(for: entry).path) ? .downloaded : .notDownloaded
        }
    }

    func state(_ entry: ModelCatalog.Entry) -> DownloadState { states[entry.id] ?? .notDownloaded }

    func addCustom(repo: String) {
        let trimmed = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.split(separator: "/").count == 2, !allEntries.contains(where: { $0.repo == trimmed }) else { return }
        customEntries.append(.init(repo: trimmed, name: trimmed.components(separatedBy: "/").last ?? trimmed,
                                   license: "See model card", licenseURL: "https://huggingface.co/\(trimmed)",
                                   approxSizeGB: 0, minMemoryGB: 0, notes: "Custom model. Must be an MLX model."))
        if let data = try? JSONEncoder().encode(customEntries) { defaults.set(data, forKey: "ai.customModels") }
        refreshStates()
    }

    // MARK: Download

    func download(_ entry: ModelCatalog.Entry) {
        guard tasks[entry.id] == nil else { return }
        states[entry.id] = .downloading(progress: 0)
        UIApplication.shared.isIdleTimerDisabled = true
        tasks[entry.id] = Task { [weak self] in
            guard let self else { return }
            do {
                try await HuggingFaceDownloader.download(repo: entry.repo, to: self.directory(for: entry)) { fraction in
                    Task { @MainActor in
                        if case .downloading = self.states[entry.id] {
                            self.states[entry.id] = .downloading(progress: fraction)
                        }
                    }
                }
                try Data().write(to: self.completeMarker(for: entry))
                self.states[entry.id] = .downloaded
            } catch is CancellationError {
                self.states[entry.id] = .notDownloaded
            } catch {
                self.states[entry.id] = .failed(error.localizedDescription)
            }
            self.tasks[entry.id] = nil
            if self.tasks.isEmpty { UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    func cancel(_ entry: ModelCatalog.Entry) {
        tasks[entry.id]?.cancel()
    }

    func delete(_ entry: ModelCatalog.Entry) {
        cancel(entry)
        try? FileManager.default.removeItem(at: directory(for: entry))
        states[entry.id] = .notDownloaded
        if choice == .local(repo: entry.repo) { choice = FoundationModelsProvider.isAvailable ? .apple : .mock }
    }

    // MARK: Provider

    func currentProvider() -> any LLMProvider {
        switch choice {
        case .local(let repo):
            if let entry = allEntries.first(where: { $0.repo == repo }), state(entry) == .downloaded {
                return MLXProvider(model: entry, directory: directory(for: entry))
            }
            return MockProvider(reply: "The selected model is not downloaded yet. Open Settings → AI to download it.")
        case .apple:
            return FoundationModelsProvider()
        case .remote:
            return remoteSettings.provider()
        case .mock:
            return MockProvider(reply: UITestSupport.isActive ? UITestSupport.mockReply : nil)
        }
    }

    var currentName: String {
        switch choice {
        case .local(let repo): return allEntries.first(where: { $0.repo == repo })?.name ?? repo
        case .apple: return "Apple Intelligence"
        case .remote: return remoteSettings.model.isEmpty ? "Cloud model" : remoteSettings.model
        case .mock: return "Mock model"
        }
    }
}

/// Downloads the files an MLX model needs from huggingface.co, skipping files already complete.
enum HuggingFaceDownloader {
    struct RemoteFile: Decodable {
        let type: String
        let path: String
        let size: Int64?
        struct LFS: Decodable { let size: Int64? }
        let lfs: LFS?
        var byteCount: Int64 { lfs?.size ?? size ?? 0 }
    }

    static func listFiles(repo: String) async throws -> [RemoteFile] {
        let url = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main")!
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw LLMError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        return try JSONDecoder().decode([RemoteFile].self, from: data)
            .filter { $0.type == "file" && ModelCatalog.isNeeded($0.path) }
    }

    static func download(repo: String, to directory: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try await listFiles(repo: repo)
        guard files.contains(where: { $0.path.hasSuffix(".safetensors") }) else {
            throw LLMError.notAvailable("\(repo) has no .safetensors weights. Pick an MLX model (mlx-community/…).")
        }
        let total = max(1, files.reduce(Int64(0)) { $0 + $1.byteCount })
        var done: Int64 = 0

        for file in files {
            try Task.checkCancellation()
            let dest = directory.appendingPathComponent(file.path)
            if let size = (try? fm.attributesOfItem(atPath: dest.path))?[.size] as? Int64,
               size == file.byteCount, file.byteCount > 0 {
                done += size
                progress(Double(done) / Double(total))
                continue
            }
            let url = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(file.path)")!
            let base = done
            try await downloadFile(from: url, to: dest) { written in
                progress(Double(base + written) / Double(total))
            }
            done += file.byteCount
        }
        progress(1)
    }

    private static func downloadFile(from url: URL, to dest: URL,
                                     progress: @escaping @Sendable (Int64) -> Void) async throws {
        let session = URLSession(configuration: .default)
        defer { session.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let box = ObservationBox()
                let task = session.downloadTask(with: url) { tempURL, response, error in
                    box.observation = nil
                    if let error { continuation.resume(throwing: error); return }
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        continuation.resume(throwing: LLMError.http(http.statusCode, url.lastPathComponent)); return
                    }
                    guard let tempURL else { continuation.resume(throwing: URLError(.cannotCreateFile)); return }
                    do {
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: tempURL, to: dest)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                box.observation = task.progress.observe(\.completedUnitCount) { p, _ in
                    progress(p.completedUnitCount)
                }
                task.resume()
            }
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    private final class ObservationBox: @unchecked Sendable {
        var observation: NSKeyValueObservation?
    }
}

/// Settings for the optional cloud provider. The API key is stored in the Keychain.
struct RemoteSettings: Equatable {
    var kind: RemoteProvider.Kind = .anthropic
    var baseURL = "https://api.anthropic.com"
    var model = ""

    static let keychainAccount = "ai.remote.apiKey"

    static func load() -> RemoteSettings {
        let d = UserDefaults.standard
        var s = RemoteSettings()
        if let k = d.string(forKey: "ai.remote.kind"), let kind = RemoteProvider.Kind(rawValue: k) { s.kind = kind }
        if let url = d.string(forKey: "ai.remote.baseURL") { s.baseURL = url }
        if let model = d.string(forKey: "ai.remote.model") { s.model = model }
        return s
    }

    func save() {
        let d = UserDefaults.standard
        d.set(kind.rawValue, forKey: "ai.remote.kind")
        d.set(baseURL, forKey: "ai.remote.baseURL")
        d.set(model, forKey: "ai.remote.model")
    }

    func provider() -> RemoteProvider {
        RemoteProvider(kind: kind, baseURL: URL(string: baseURL) ?? URL(string: "https://invalid.invalid")!,
                       model: model, apiKey: Keychain.get(Self.keychainAccount) ?? "")
    }
}
