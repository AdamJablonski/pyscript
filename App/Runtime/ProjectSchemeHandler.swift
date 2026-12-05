import Foundation
import WebKit

/// Serves a project's folder at `cider://app/<path>`. Gives each running app a stable
/// origin so relative URLs, ES modules and `fetch()` of project files work.
@MainActor
final class ProjectSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "cider"
    nonisolated static let entryURL = URL(string: "\(scheme)://app/index.html")!

    let projectRoot: URL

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
            let message = "Not found: \(rawPath)"
            return Response(statusCode: 404, contentType: "text/plain; charset=utf-8", body: Data(message.utf8))
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let result = Self.response(forPath: url.path, in: projectRoot)
        let headers = [
            "Content-Type": result.contentType,
            "Content-Length": String(result.body.count),
            "Cache-Control": "no-store",
            "Access-Control-Allow-Origin": "*",
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: result.statusCode,
                                             httpVersion: "HTTP/1.1", headerFields: headers) else {
            urlSchemeTask.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(result.body)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // Responses are produced synchronously in `start`, so there is nothing to cancel.
    }
}
