import Foundation

@MainActor
final class GitViewModel: ObservableObject {
    let service: GitService

    @Published private(set) var isRepo = false
    @Published private(set) var info: GitRepoInfo?
    @Published private(set) var changes: [GitStatusEntry] = []
    @Published private(set) var history: [GitCommitInfo] = []
    @Published private(set) var busy: String?
    @Published private(set) var progress: Double?
    @Published var message = ""
    @Published var errorMessage: String?
    @Published var notice: String?

    init(root: URL) {
        service = GitService(root: root)
        service.onProgress = { [weak self] phase, fraction in
            self?.busy = phase
            self?.progress = fraction
        }
    }

    var remoteURL: String? { info?.remotes.first(where: { $0.remote == "origin" })?.url ?? info?.remotes.first?.url }

    func refresh() async {
        isRepo = await service.isRepo()
        guard isRepo else { info = nil; changes = []; history = []; return }
        do {
            info = try await service.info()
            changes = try await service.status()
            history = try await service.log(depth: 30)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func run(_ label: String, _ work: () async throws -> Void) async {
        busy = label
        progress = nil
        errorMessage = nil
        defer { busy = nil; progress = nil }
        do {
            try await work()
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    func initRepo() async {
        await run("Creating repository") { try await service.initRepo() }
    }

    func setRemote(_ url: String) async {
        await run("Setting remote") { try await service.setRemote(url.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    func commit() async {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { errorMessage = "Write a commit message first."; return }
        await run("Committing") {
            try await service.commitAll(message: text)
            message = ""
            notice = "Committed."
        }
    }

    func push() async {
        await run("Pushing") { try await service.push(); notice = "Pushed to \(remoteURL ?? "remote")." }
    }

    func pull() async {
        await run("Pulling") { try await service.pull(); notice = "Up to date." }
    }

    func checkout(_ branch: String) async {
        await run("Switching branch") { try await service.checkout(branch) }
    }

    func createBranch(_ name: String) async {
        await run("Creating branch") { try await service.createBranch(name.trimmingCharacters(in: .whitespaces)) }
    }

    func discard(_ path: String) async {
        await run("Discarding") { try await service.discard(path) }
    }

    func diff(for entry: GitStatusEntry, workspace: ProjectWorkspace) async -> (before: String, after: String) {
        let before = (try? await service.readHead(entry.path)) ?? ""
        let after = entry.status == "deleted" ? "" : ((try? workspace.read(entry.path)) ?? "")
        return (before ?? "", after)
    }

    /// Asks the current model for a one-line commit message based on the changes.
    func suggestMessage(workspace: ProjectWorkspace) async {
        busy = "Writing message"
        defer { busy = nil }
        var summary = ""
        for entry in changes.prefix(8) {
            let d = await diff(for: entry, workspace: workspace)
            let lines = LineDiff.hunks(LineDiff.diff(d.before, d.after), context: 1).compactMap { line -> String? in
                switch line {
                case .added(let s)?: return "+" + s
                case .removed(let s)?: return "-" + s
                default: return nil
                }
            }
            summary += "\(entry.status) \(entry.path)\n" + lines.prefix(30).joined(separator: "\n") + "\n\n"
        }
        let provider = ModelManager.shared.currentProvider()
        let prompt = [
            ChatMessage(role: .system, content: "Write a git commit message: one imperative line under 60 characters, no quotes, no prefix. Reply with the line only."),
            ChatMessage(role: .user, content: String(summary.prefix(6_000))),
        ]
        var text = ""
        do {
            for try await chunk in provider.stream(prompt, options: GenerationOptions(maxTokens: 60, temperature: 0.2)) {
                text += chunk
            }
            let line = AssistantViewModel.stripThinking(text).components(separatedBy: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
            message = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'` ")).trimmingCharacters(in: .whitespaces)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
