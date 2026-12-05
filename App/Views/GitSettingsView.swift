import SwiftUI
import UIKit

/// Git credentials: "Sign in with GitHub" (device flow) or a personal access token, stored
/// in the Keychain.
struct GitSettingsView: View {
    @AppStorage("git.authorName") private var authorName = ""
    @AppStorage("git.authorEmail") private var authorEmail = ""
    @AppStorage(GitHubDeviceFlow.clientIDDefaultsKey) private var clientID = ""
    @AppStorage(GitCredentials.githubLoginKey) private var githubLogin = ""
    @State private var token = Keychain.get(GitCredentials.tokenAccount) ?? ""
    @StateObject private var signIn = GitHubSignInModel()

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $authorName)
                    .textContentType(.name)
                TextField("Email", text: $authorEmail)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.emailAddress)
            } header: {
                Text("Commit author")
            }

            Section {
                githubSection
            } header: {
                Text("GitHub")
            } footer: {
                Text(githubFooter)
            }

            Section {
                SecureField("Personal access token", text: $token)
                    .onChange(of: token) { _, value in
                        // Ignore the change made by signing in or out.
                        guard value != (Keychain.get(GitCredentials.tokenAccount) ?? "") else { return }
                        GitCredentials.setManualToken(value)
                    }
            } header: {
                Text("Or use a token")
            } footer: {
                Text("Used for clone, pull and push over HTTPS with any host (for example a GitHub fine-grained token with Contents read/write). Stored in the Keychain on this device only.")
            }

            Section {
                TextField("OAuth app client ID", text: $clientID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.body.monospaced())
            } header: {
                Text("Advanced")
            } footer: {
                Text("GitHub sign-in uses an OAuth app with Device Flow enabled. Leave empty to use the one built into the app, if any. Client IDs are not secret.")
            }
        }
        .navigationTitle("Git")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: signIn.signedInToken) { _, value in
            if let value { token = value }
        }
        .onDisappear { signIn.cancel() }
    }

    @ViewBuilder
    private var githubSection: some View {
        if !githubLogin.isEmpty && !token.isEmpty {
            LabeledContent("Signed in as", value: "@\(githubLogin)")
            Button("Sign out", role: .destructive) {
                GitCredentials.signOut()
                token = ""
            }
        } else {
            switch signIn.state {
            case .idle, .failed:
                Button {
                    signIn.start(authorName: $authorName, authorEmail: $authorEmail)
                } label: {
                    Label("Sign in with GitHub", systemImage: "person.badge.key")
                }
                .disabled(GitHubDeviceFlow.configuredClientID == nil)
                if case .failed(let message) = signIn.state {
                    Text(message).foregroundStyle(.red).font(.footnote)
                }
            case .requesting:
                HStack {
                    ProgressView()
                    Text("Contacting GitHub…")
                }
            case .waiting(let code):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Enter this code on GitHub:")
                    Text(code.userCode)
                        .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("github-user-code")
                }
                Button {
                    UIPasteboard.general.string = code.userCode
                    UIApplication.shared.open(code.verificationURI)
                } label: {
                    Label("Copy code and open GitHub", systemImage: "arrow.up.forward.app")
                }
                HStack {
                    ProgressView()
                    Text("Waiting for you to approve…").foregroundStyle(.secondary)
                }
                Button("Cancel", role: .cancel) { signIn.cancel() }
            }
        }
    }

    private var githubFooter: String {
        if GitHubDeviceFlow.configuredClientID == nil {
            return "Sign-in needs an OAuth app client ID (see Advanced below). You can use a personal access token instead."
        }
        return "Signs in with a one-time code; no password is entered in Cider. The token is only sent to github.com and stored in the Keychain on this device."
    }
}

/// Runs the device flow for `GitSettingsView`.
@MainActor
final class GitHubSignInModel: ObservableObject {
    enum State: Equatable {
        case idle
        case requesting
        case waiting(GitHubDeviceFlow.DeviceCode)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    /// The new token once signed in.
    @Published private(set) var signedInToken: String?
    private var task: Task<Void, Never>?

    func start(authorName: Binding<String>, authorEmail: Binding<String>) {
        guard let clientID = GitHubDeviceFlow.configuredClientID else {
            state = .failed(GitHubDeviceFlow.FlowError.noClientID.localizedDescription)
            return
        }
        task?.cancel()
        state = .requesting
        let flow = GitHubDeviceFlow(clientID: clientID)
        task = Task {
            do {
                let code = try await flow.start()
                state = .waiting(code)
                let token = try await flow.waitForToken(code)
                // The account name is a nicety; the token works without it.
                let user = try? await flow.user(token: token)
                GitCredentials.setGitHubToken(token, login: user?.login ?? "GitHub")
                if let user {
                    if authorName.wrappedValue.isEmpty { authorName.wrappedValue = user.name ?? user.login }
                    if authorEmail.wrappedValue.isEmpty { authorEmail.wrappedValue = user.email ?? user.noreplyEmail }
                }
                signedInToken = token
                state = .idle
            } catch is CancellationError {
                state = .idle
            } catch {
                state = Task.isCancelled ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if case .failed = state { return }
        state = .idle
    }
}

enum GitCredentials {
    static let tokenAccount = "git.token"
    /// The host the token may be sent to; nil (a pasted token) means any host.
    static let tokenHostKey = "git.tokenHost"
    static let githubLoginKey = "git.githubLogin"

    static var token: String { Keychain.get(tokenAccount) ?? "" }
    static var tokenHost: String? { UserDefaults.standard.string(forKey: tokenHostKey) }

    static func setGitHubToken(_ token: String, login: String) {
        Keychain.set(token, for: tokenAccount)
        UserDefaults.standard.set(GitHubDeviceFlow.tokenHost, forKey: tokenHostKey)
        UserDefaults.standard.set(login, forKey: githubLoginKey)
    }

    static func setManualToken(_ token: String) {
        Keychain.set(token, for: tokenAccount)
        UserDefaults.standard.removeObject(forKey: tokenHostKey)
        UserDefaults.standard.removeObject(forKey: githubLoginKey)
    }

    static func signOut() { setManualToken("") }

    static var author: (name: String, email: String) {
        let d = UserDefaults.standard
        let name = d.string(forKey: "git.authorName").flatMap { $0.isEmpty ? nil : $0 } ?? "Cider"
        let email = d.string(forKey: "git.authorEmail").flatMap { $0.isEmpty ? nil : $0 } ?? "cider@localhost"
        return (name, email)
    }
}
