import Foundation
import WebKit

/// Serves a project's folder at `cider://app/<path>`. Gives each running app a stable
/// origin so relative URLs, ES modules and `fetch()` of project files work.
/// `cider://app/__cider/runtime/pyodide/<file>` is served from `RuntimeStore` (Python).
@MainActor
final class ProjectSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "cider"
    nonisolated static let entryURL = URL(string: "\(scheme)://app/index.html")!

    let projectRoot: URL
    var entryPath = "index.html"
    private var stopped: Set<ObjectIdentifier> = []

    init(projectRoot: URL) {
        self.projectRoot = projectRoot
    }

    struct Response {
        let statusCode: Int
        let contentType: String
        let body: Data
    }

    /// Pure lookup, separated from WebKit for testing.
    nonisolated static func response(forPath rawPath: String, in root: URL) -> Response {
        var path = rawPath
        if path.isEmpty || path.hasSuffix("/") { path += "index.html" }
        do {
            var url = try ProjectPaths.resolve(path, in: root)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                url.appendPathComponent("index.html")
            }
            let data = try Data(contentsOf: url)
            return Response(statusCode: 200, contentType: MIME.type(forExtension: url.pathExtension), body: data)
        } catch {
            return notFound(rawPath)
        }
    }

    nonisolated static func notFound(_ path: String) -> Response {
        Response(statusCode: 404, contentType: "text/plain; charset=utf-8", body: Data("Not found: \(path)".utf8))
    }

    /// "/__cider/runtime/pyodide/pyodide.js" → "pyodide.js"
    nonisolated static func runtimeFile(forPath path: String) -> String? {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard trimmed.hasPrefix(RuntimeStore.routePrefix) else { return nil }
        return String(trimmed.dropFirst(RuntimeStore.routePrefix.count))
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        if let file = Self.runtimeFile(forPath: url.path) {
            let id = ObjectIdentifier(urlSchemeTask)
            Task {
                let result: Response
                do {
                    let data = try await RuntimeStore.shared.data(for: file)
                    result = Response(statusCode: 200, contentType: MIME.type(forExtension: (file as NSString).pathExtension), body: data)
                } catch {
                    result = Response(statusCode: 502, contentType: "text/plain; charset=utf-8",
                                      body: Data("Python runtime file \(file) is not available offline yet: \(error.localizedDescription)".utf8))
                }
                guard !stopped.contains(id) else { stopped.remove(id); return }
                finish(urlSchemeTask, url: url, result)
            }
            return
        }
        var path = url.path
        if path == "/" || path.isEmpty { path = entryPath }
        finish(urlSchemeTask, url: url, Self.response(forPath: path, in: projectRoot))
    }

    private func finish(_ task: WKURLSchemeTask, url: URL, _ result: Response) {
        let headers = [
            "Content-Type": result.contentType,
            "Content-Length": String(result.body.count),
            "Cache-Control": "no-store",
            "Access-Control-Allow-Origin": "*",
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: result.statusCode,
                                             httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(result.body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        stopped.insert(ObjectIdentifier(urlSchemeTask))
    }
}
