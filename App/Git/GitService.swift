import Foundation
import WebKit

struct GitError: LocalizedError, Equatable {
    let code: String
    let message: String
    var errorDescription: String? { message }
}

struct GitStatusEntry: Identifiable, Equatable, Decodable {
    let path: String
    let status: String   // untracked | added | modified | deleted
    var id: String { path }
}

struct GitCommitInfo: Identifiable, Equatable, Decodable {
    let oid: String
    let message: String
    let author: String
    let timestamp: Double
    var id: String { oid }
}

struct GitRepoInfo: Equatable, Decodable {
    struct Remote: Equatable, Decodable { let remote: String; let url: String }
    let branch: String?
    let branches: [String]
    let remotes: [Remote]
    let head: String?
}

/// Runs isomorphic-git (`WebRuntime/git`) in a hidden WKWebView whose file system is one project
/// folder and whose network goes through URLSession.
@MainActor
final class GitService: NSObject {
    let root: URL
    private var webView: WKWebView?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isReady = false
    var onProgress: ((String, Double?) -> Void)?

    static let bridgeURL = Bundle.main.url(forResource: "git", withExtension: "html", subdirectory: "WebRuntime/git")

    init(root: URL) {
        self.root = root
        super.init()
    }

    private func start() async {
        if isReady { return }
        if webView == nil {
            let config = WKWebViewConfiguration()
            let ucc = config.userContentController
            let fsHandler = GitFSHandler(root: root)
            ucc.addScriptMessageHandler(fsHandler, contentWorld: .page, name: "gitfs")
            ucc.addScriptMessageHandler(GitHTTPHandler(), contentWorld: .page, name: "githttp")
            ucc.add(WeakScriptMessageHandler(self), name: "gitlog")
            let webView = WKWebView(frame: .zero, configuration: config)
            webView.isInspectable = true
            self.webView = webView
            if let url = Self.bridgeURL {
                webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            }
        }
        await withCheckedContinuation { continuation in
            if isReady { continuation.resume() } else { waiting.append(continuation) }
        }
    }

    /// Calls `ciderGit.<op>(args)` and decodes `value`.
    func call<T: Decodable>(_ op: String, _ args: [String: Any] = [:], as: T.Type = T.self) async throws -> T {
        await start()
        guard let webView else { throw GitError(code: "Unavailable", message: "Git is not available.") }
        let raw = try await webView.callAsyncJavaScript("return await ciderGit[op](args)",
                                                         arguments: ["op": op, "args": args],
                                                         in: nil, contentWorld: .page)
        guard let dict = raw as? [String: Any] else {
            throw GitError(code: "Bridge", message: "Unexpected reply from Git.")
        }
        if dict["ok"] as? Bool != true {
            let err = dict["error"] as? [String: Any]
            throw GitError(code: err?["code"] as? String ?? "Error",
                           message: Self.friendly(err?["message"] as? String ?? "Git failed."))
        }
        let value = dict["value"] ?? NSNull()
        let data = try JSONSerialization.data(withJSONObject: ["v": value])
        return try JSONDecoder().decode(GitValueBox<T>.self, from: data).v
    }

    static func friendly(_ message: String) -> String {
        if message.contains("401") || message.lowercased().contains("auth") {
            return "Authentication failed. Sign in with GitHub or add a token in Settings → Git. (\(message))"
        }
        return message
    }

    // MARK: Operations

    func isRepo() async -> Bool { (try? await call("isRepo", as: Bool.self)) ?? false }
    func initRepo(defaultBranch: String = "main") async throws { _ = try await call("init", ["defaultBranch": defaultBranch], as: Bool.self) }
    func info() async throws -> GitRepoInfo { try await call("info") }
    func status() async throws -> [GitStatusEntry] { try await call("status") }
    func log(depth: Int = 20) async throws -> [GitCommitInfo] { try await call("log", ["depth": depth]) }
    func readHead(_ path: String) async throws -> String? { try await call("readHead", ["filepath": path], as: String?.self) }
    func setRemote(_ url: String) async throws { _ = try await call("setRemote", ["url": url], as: Bool.self) }
    func createBranch(_ name: String) async throws { _ = try await call("createBranch", ["name": name], as: Bool.self) }
    func checkout(_ ref: String) async throws { _ = try await call("checkout", ["ref": ref], as: Bool.self) }
    func discard(_ path: String) async throws { _ = try await call("discard", ["filepath": path], as: Bool.self) }

    @discardableResult
    func commitAll(message: String) async throws -> String {
        let author = GitCredentials.author
        return try await call("commitAll", ["message": message, "name": author.name, "email": author.email])
    }

    func clone(url: String, ref: String? = nil, depth: Int = 50) async throws {
        var args = Self.withCredentials(["url": url, "depth": depth])
        if let ref, !ref.isEmpty { args["ref"] = ref }
        _ = try await call("clone", args, as: Bool.self)
    }

    func push(force: Bool = false) async throws {
        struct PushResult: Decodable { let ok: Bool }
        _ = try await call("push", Self.withCredentials(["force": force]), as: PushResult.self)
    }

    func pull() async throws {
        let author = GitCredentials.author
        _ = try await call("pull", Self.withCredentials(["name": author.name, "email": author.email]), as: Bool.self)
    }

    /// The token, and the only host it may be sent to when it came from "Sign in with GitHub".
    nonisolated static func withCredentials(_ args: [String: Any],
                                            token: String = GitCredentials.token,
                                            tokenHost: String? = GitCredentials.tokenHost) -> [String: Any] {
        var result = args
        result["token"] = token
        if let tokenHost { result["tokenHost"] = tokenHost }
        return result
    }
}

extension GitService: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let phase = body["phase"] as? String else { return }
        if phase == "ready" {
            isReady = true
            waiting.forEach { $0.resume() }
            waiting.removeAll()
            return
        }
        let loaded = (body["loaded"] as? NSNumber)?.doubleValue ?? 0
        let total = (body["total"] as? NSNumber)?.doubleValue ?? 0
        onProgress?(phase, total > 0 ? loaded / total : nil)
    }
}

/// File system for isomorphic-git, scoped to one folder. Paths arrive like "/.git/HEAD" or ".".
@MainActor
final class GitFSHandler: NSObject, WKScriptMessageHandlerWithReply {
    let root: URL
    private let fm = FileManager.default

    init(root: URL) {
        self.root = root
    }

    struct FSError: Error {
        let code: String
        let message: String
    }

    /// Maps a bridge path to a URL inside `root`. "", "/" and "." are the root.
    func url(for path: String) throws -> URL {
        let parts = path.split(separator: "/").map(String.init).filter { $0 != "." && !$0.isEmpty }
        if parts.isEmpty { return root }
        do {
            return try ProjectPaths.resolve(parts.joined(separator: "/"), in: root)
        } catch {
            throw FSError(code: "EACCES", message: "Path outside the project: \(path)")
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any], let op = body["op"] as? String else {
            replyHandler(["error": ["code": "EINVAL", "message": "Bad request"]], nil)
            return
        }
        do {
            replyHandler(try perform(op, body), nil)
        } catch let e as FSError {
            replyHandler(["error": ["code": e.code, "message": "\(e.code): \(e.message)"]], nil)
        } catch {
            replyHandler(["error": ["code": Self.code(for: error), "message": error.localizedDescription]], nil)
        }
    }

    static func code(for error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return "ENOENT"
            case NSFileWriteFileExistsError: return "EEXIST"
            default: break
            }
        }
        if ns.domain == NSPOSIXErrorDomain, let code = POSIXErrorCode(rawValue: Int32(ns.code)) {
            switch code {
            case .ENOENT: return "ENOENT"
            case .EEXIST: return "EEXIST"
            case .ENOTDIR: return "ENOTDIR"
            case .ENOTEMPTY: return "ENOTEMPTY"
            default: break
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error { return code(for: underlying) }
        return "EIO"
    }

    func perform(_ op: String, _ body: [String: Any]) throws -> [String: Any] {
        let path = body["path"] as? String ?? ""
        let url = try url(for: path)
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)

        switch op {
        case "readFile":
            guard exists, !isDir.boolValue else { throw FSError(code: "ENOENT", message: path) }
            return ["data": try Data(contentsOf: url).base64EncodedString()]

        case "writeFile":
            let parent = url.deletingLastPathComponent()
            var parentIsDir: ObjCBool = false
            guard fm.fileExists(atPath: parent.path, isDirectory: &parentIsDir), parentIsDir.boolValue else {
                throw FSError(code: "ENOENT", message: path)
            }
            let data = Data(base64Encoded: body["data"] as? String ?? "") ?? Data()
            try data.write(to: url, options: .atomic)
            if let mode = (body["mode"] as? NSNumber)?.intValue {
                try? fm.setAttributes([.posixPermissions: mode & 0o777], ofItemAtPath: url.path)
            }
            return [:]

        case "unlink":
            guard exists else { throw FSError(code: "ENOENT", message: path) }
            try fm.removeItem(at: url)
            return [:]

        case "readdir":
            guard exists else { throw FSError(code: "ENOENT", message: path) }
            guard isDir.boolValue else { throw FSError(code: "ENOTDIR", message: path) }
            return ["entries": try fm.contentsOfDirectory(atPath: url.path)]

        case "mkdir":
            if exists { throw FSError(code: "EEXIST", message: path) }
            var parentIsDir: ObjCBool = false
            guard fm.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &parentIsDir),
                  parentIsDir.boolValue else { throw FSError(code: "ENOENT", message: path) }
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            return [:]

        case "rmdir":
            guard exists else { throw FSError(code: "ENOENT", message: path) }
            if !(try fm.contentsOfDirectory(atPath: url.path)).isEmpty { throw FSError(code: "ENOTEMPTY", message: path) }
            try fm.removeItem(at: url)
            return [:]

        case "stat":
            let attrs: [FileAttributeKey: Any]
            do { attrs = try fm.attributesOfItem(atPath: url.path) } catch { throw FSError(code: "ENOENT", message: path) }
            let type = attrs[.type] as? FileAttributeType
            let kind = type == .typeDirectory ? "dir" : type == .typeSymbolicLink ? "symlink" : "file"
            let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
            let mode = (kind == "dir" ? 0o040000 : kind == "symlink" ? 0o120000 : 0o100000) | perms
            let mtime = ((attrs[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970 * 1000
            let ctime = ((attrs[.creationDate] as? Date) ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970 * 1000
            return [
                "type": kind,
                "mode": mode,
                "size": (attrs[.size] as? NSNumber)?.intValue ?? 0,
                "ino": (attrs[.systemFileNumber] as? NSNumber)?.intValue ?? 0,
                "dev": (attrs[.systemNumber] as? NSNumber)?.intValue ?? 0,
                "uid": (attrs[.ownerAccountID] as? NSNumber)?.intValue ?? 0,
                "gid": (attrs[.groupOwnerAccountID] as? NSNumber)?.intValue ?? 0,
                "mtimeMs": mtime,
                "ctimeMs": max(ctime, mtime),
            ]

        case "readlink":
            return ["target": try fm.destinationOfSymbolicLink(atPath: url.path)]

        case "symlink":
            // Symlinks are written as small files: iOS sandbox apps rarely need real links.
            let target = body["target"] as? String ?? ""
            try Data(target.utf8).write(to: url)
            return [:]

        case "chmod":
            if let mode = (body["mode"] as? NSNumber)?.intValue {
                try? fm.setAttributes([.posixPermissions: mode & 0o777], ofItemAtPath: url.path)
            }
            return [:]

        default:
            throw FSError(code: "ENOSYS", message: op)
        }
    }
}

/// HTTP for isomorphic-git through URLSession (no CORS, works with the system proxy).
@MainActor
final class GitHTTPHandler: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let body = message.body as? [String: Any],
              let urlString = body["url"] as? String, let url = URL(string: urlString),
              url.scheme == "https" || url.scheme == "http" else {
            replyHandler(["error": "Invalid URL"], nil)
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = body["method"] as? String ?? "GET"
        for (key, value) in body["headers"] as? [String: String] ?? [:] {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let b64 = body["body"] as? String, let data = Data(base64Encoded: b64) {
            request.httpBody = data
        }
        request.timeoutInterval = 120
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let http = response as? HTTPURLResponse
                var headers: [String: String] = [:]
                for (k, v) in http?.allHeaderFields ?? [:] {
                    if let k = k as? String { headers[k.lowercased()] = "\(v)" }
                }
                replyHandler([
                    "url": http?.url?.absoluteString ?? urlString,
                    "statusCode": http?.statusCode ?? 0,
                    "statusMessage": HTTPURLResponse.localizedString(forStatusCode: http?.statusCode ?? 0),
                    "headers": headers,
                    "body": data.base64EncodedString(),
                ], nil)
            } catch {
                replyHandler(["error": error.localizedDescription], nil)
            }
        }
    }
}

private struct GitValueBox<T: Decodable>: Decodable { let v: T }
