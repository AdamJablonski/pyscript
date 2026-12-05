import SwiftUI

/// Git credentials. HTTPS with a personal access token, stored in the Keychain.
struct GitSettingsView: View {
    @AppStorage("git.authorName") private var authorName = ""
    @AppStorage("git.authorEmail") private var authorEmail = ""
    @State private var token = Keychain.get(GitCredentials.tokenAccount) ?? ""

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
                SecureField("Personal access token", text: $token)
                    .onChange(of: token) { _, value in Keychain.set(value, for: GitCredentials.tokenAccount) }
            } header: {
                Text("HTTPS token")
            } footer: {
                Text("Used for clone, pull and push over HTTPS (for example a GitHub fine-grained token with Contents read/write). Stored in the Keychain on this device only.")
            }
        }
        .navigationTitle("Git")
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum GitCredentials {
    static let tokenAccount = "git.token"

    static var author: (name: String, email: String) {
        let d = UserDefaults.standard
        let name = d.string(forKey: "git.authorName").flatMap { $0.isEmpty ? nil : $0 } ?? "Cider"
        let email = d.string(forKey: "git.authorEmail").flatMap { $0.isEmpty ? nil : $0 } ?? "cider@localhost"
        return (name, email)
    }
}
