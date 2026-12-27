import Foundation
import WebKit

/// 用 epub:// 协议提供书内资源和内置字体。
final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "epub"
    static let fontPrefix = "__reader__/"
    private let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    static func url(for path: String, asHTML: Bool = false) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "book"
        components.path = "/" + path
        if asHTML { components.query = "html=1" }
        return components.url
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return fail(task) }
        let path = String(url.path.drop(while: { $0 == "/" }))

        let file: URL?
        if path.hasPrefix(Self.fontPrefix) {
            let name = String(path.dropFirst(Self.fontPrefix.count))
            guard ["BookSong.woff2", "BookKai.woff2"].contains(name) else { return fail(task) }
            let nsName = name as NSString
            file = Bundle.main.url(forResource: nsName.deletingPathExtension, withExtension: nsName.pathExtension)
        } else {
            let candidate = root.appendingPathComponent(path).standardizedFileURL
            file = candidate.path.hasPrefix(root.path + "/") ? candidate : nil
        }
        guard let file, var data = try? Data(contentsOf: file) else { return fail(task) }

        let ext = file.pathExtension.lowercased()
        var mime = Self.mimeTypes[ext] ?? "application/octet-stream"
        let isPage = ["html", "htm", "xhtml"].contains(ext)
        if isPage && url.query == "html=1" { mime = "text/html" }

        // WebKit 会丢弃未知属性 duokan-bleed，改写成 CSS 自定义属性后 JS 才读得到
        if (isPage || ext == "css"), let text = String(data: data, encoding: .utf8) {
            let patched = text.replacingOccurrences(of: #"(?<![-\w])duokan-bleed\s*:"#,
                                                    with: "--duokan-bleed:", options: .regularExpression)
            data = Data(patched.utf8)
        }

        var headers = ["Content-Type": mime, "Content-Length": "\(data.count)",
                       "Access-Control-Allow-Origin": "*"]
        if isPage || ext == "css" { headers["Content-Type"] = mime + "; charset=utf-8" }
        guard let response = HTTPURLResponse(url: url, statusCode: 200,
                                             httpVersion: "HTTP/1.1", headerFields: headers) else {
            return fail(task)
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    // 全部同步返回，无需取消
    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private func fail(_ task: WKURLSchemeTask) {
        task.didFailWithError(URLError(.fileDoesNotExist))
    }

    private static let mimeTypes: [String: String] = [
        "xhtml": "application/xhtml+xml", "html": "application/xhtml+xml", "htm": "application/xhtml+xml",
        "css": "text/css", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png",
        "gif": "image/gif", "svg": "image/svg+xml", "webp": "image/webp",
        "ttf": "font/ttf", "otf": "font/otf", "woff": "font/woff", "woff2": "font/woff2",
    ]
}
