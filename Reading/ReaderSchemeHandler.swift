import Foundation
import WebKit

/// 用 epub:// 协议提供书内资源和内置字体。
final class ReaderSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "epub"
    static let fontPrefix = "__reader__/"
    private static let bundledFonts: Set<String> = ["BookSong.woff2", "BookKai.woff2"]
    /// 处理过的资源。字体每章都要请求一次，缓存后不再重复读盘和跑正则。
    private static let cache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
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
        guard let url = task.request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let decodedPath = components.percentEncodedPath.removingPercentEncoding
        else { return fail(task) }
        let path = String(decodedPath.drop(while: { $0 == "/" }))

        let file: URL?
        if path.hasPrefix(Self.fontPrefix) {
            let name = String(path.dropFirst(Self.fontPrefix.count))
            guard !name.isEmpty, !name.contains("/"), !name.contains("\\"),
                  name != ".", name != ".." else { return fail(task) }
            let parts = name as NSString
            if Self.bundledFonts.contains(name) {
                file = Bundle.main.url(forResource: parts.deletingPathExtension, withExtension: parts.pathExtension)
            } else {
                let directory = ReaderFont.fontsDirectory.standardizedFileURL
                let candidate = directory.appendingPathComponent(name).standardizedFileURL
                file = candidate.path.hasPrefix(directory.path + "/")
                    && FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
            }
        } else {
            let candidate = root.appendingPathComponent(path).standardizedFileURL
            file = candidate.path.hasPrefix(root.path + "/") ? candidate : nil
        }
        guard let file else { return fail(task) }

        let ext = file.pathExtension.lowercased()
        var mime = Self.mimeTypes[ext] ?? "application/octet-stream"
        let isPage = ["html", "htm", "xhtml"].contains(ext)
        if isPage && url.query == "html=1" { mime = "text/html" }
        guard let data = Self.load(file, patch: isPage || ext == "css") else { return fail(task) }

        var headers = ["Content-Type": mime, "Content-Length": "\(data.count)",
                       "Access-Control-Allow-Origin": "*", "Cache-Control": "no-store"]
        if isPage || ext == "css" { headers["Content-Type"] = mime + "; charset=utf-8" }
        guard let response = HTTPURLResponse(url: url, statusCode: 200,
                                             httpVersion: "HTTP/1.1", headerFields: headers) else {
            return fail(task)
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private static func load(_ file: URL, patch: Bool) -> Data? {
        // 键里带修改时间和大小：编辑、查找替换、还原之后自动读新内容
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        let key = "\(file.path)|\(modified)|\(size)" as NSString
        if let cached = cache.object(forKey: key) { return cached as Data }
        guard var data = try? Data(contentsOf: file) else { return nil }
        // WebKit 会丢弃未知属性 duokan-bleed，改写成 CSS 自定义属性后 JS 才读得到。
        // 没有这个词的文件（绝大多数章节）不做字符串转换。
        if patch, data.range(of: Data("duokan-bleed".utf8)) != nil,
           let text = String(data: data, encoding: .utf8) {
            let patched = text.replacingOccurrences(of: #"(?<![-\w])duokan-bleed\s*:"#,
                                                    with: "--duokan-bleed:", options: .regularExpression)
            data = Data(patched.utf8)
        }
        cache.setObject(data as NSData, forKey: key, cost: data.count)
        return data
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
