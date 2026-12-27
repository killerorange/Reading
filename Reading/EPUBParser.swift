import Foundation

struct EPUBInfo {
    var title: String
    var author: String
    var coverPath: String?
    var spine: [String]
    var toc: [TOCItem]
}

enum EPUBError: Error {
    case missingContainer
    case missingOPF
    case emptySpine
}

/// 收集 XML 元素（名字、属性、文本、层级）的轻量解析器，够 EPUB 元数据用。
final class SimpleXMLParser: NSObject, XMLParserDelegate {
    struct Element {
        var name: String
        var attributes: [String: String]
        var text: String
        var depth: Int
    }

    private(set) var elements: [Element] = []
    private var stack: [(name: String, attributes: [String: String], text: String)] = []

    func parse(_ data: Data) -> [Element] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        parser.parse()
        return elements
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {
        stack.append((elementName, attributeDict, ""))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if !stack.isEmpty {
            stack[stack.count - 1].text += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        guard let top = stack.popLast() else { return }
        elements.append(Element(name: top.name, attributes: top.attributes,
                                text: top.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                depth: stack.count))
        if !stack.isEmpty {
            stack[stack.count - 1].text += top.text
        }
    }
}

enum EPUBParser {
    /// 解析已解压目录中的 EPUB 结构。路径均相对解压根目录。
    static func parse(extractedRoot: URL) throws -> EPUBInfo {
        let containerURL = extractedRoot.appendingPathComponent("META-INF/container.xml")
        guard let containerData = try? Data(contentsOf: containerURL) else {
            throw EPUBError.missingContainer
        }
        let containerElements = SimpleXMLParser().parse(containerData)
        guard let opfPath = containerElements.first(where: { $0.name == "rootfile" })?.attributes["full-path"] else {
            throw EPUBError.missingOPF
        }
        let opfURL = extractedRoot.appendingPathComponent(opfPath)
        guard let opfData = try? Data(contentsOf: opfURL) else { throw EPUBError.missingOPF }
        let opfDir = (opfPath as NSString).deletingLastPathComponent
        let elements = SimpleXMLParser().parse(opfData)

        func localName(_ name: String) -> String {
            name.components(separatedBy: ":").last ?? name
        }
        func resolve(_ href: String) -> String {
            let decoded = href.removingPercentEncoding ?? href
            let joined = opfDir.isEmpty ? decoded : opfDir + "/" + decoded
            return normalizePath(joined)
        }

        var title = ""
        var author = ""
        var coverID: String?
        var manifest: [String: (href: String, mediaType: String, properties: String)] = [:]
        var spineIDs: [String] = []
        var tocID: String?

        for element in elements {
            switch localName(element.name) {
            case "title" where title.isEmpty:
                title = element.text
            case "creator" where author.isEmpty:
                author = element.text
            case "meta" where element.attributes["name"] == "cover":
                coverID = element.attributes["content"]
            case "item":
                if let id = element.attributes["id"], let href = element.attributes["href"] {
                    manifest[id] = (href, element.attributes["media-type"] ?? "",
                                    element.attributes["properties"] ?? "")
                }
            case "spine":
                tocID = element.attributes["toc"]
            case "itemref":
                if let idref = element.attributes["idref"],
                   element.attributes["linear"] != "no" {
                    spineIDs.append(idref)
                }
            default:
                break
            }
        }

        let spine = spineIDs.compactMap { manifest[$0].map { resolve($0.href) } }
        guard !spine.isEmpty else { throw EPUBError.emptySpine }

        // 封面：先找 properties=cover-image，再找 meta cover 指向的条目
        var coverPath: String?
        if let cover = manifest.values.first(where: { $0.properties.contains("cover-image") }) {
            coverPath = resolve(cover.href)
        } else if let coverID, let cover = manifest[coverID] {
            coverPath = resolve(cover.href)
        }

        // 目录：优先 EPUB3 nav，其次 NCX
        var toc: [TOCItem] = []
        if let nav = manifest.values.first(where: { $0.properties.contains("nav") }) {
            toc = parseNav(extractedRoot: extractedRoot, navPath: resolve(nav.href))
        }
        if toc.isEmpty, let tocID, let ncx = manifest[tocID] {
            toc = parseNCX(extractedRoot: extractedRoot, ncxPath: resolve(ncx.href))
        }
        if toc.isEmpty {
            toc = spine.enumerated().map {
                TOCItem(title: "第 \($0.offset + 1) 节", href: $0.element, level: 0)
            }
        }

        return EPUBInfo(title: title.isEmpty ? "未命名" : title,
                        author: author, coverPath: coverPath, spine: spine, toc: toc)
    }

    static func normalizePath(_ path: String) -> String {
        var parts: [String] = []
        for part in path.components(separatedBy: "/") {
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
            } else if part != "." && !part.isEmpty {
                parts.append(part)
            }
        }
        return parts.joined(separator: "/")
    }

    private static func parseNav(extractedRoot: URL, navPath: String) -> [TOCItem] {
        let url = extractedRoot.appendingPathComponent(navPath)
        guard let data = try? Data(contentsOf: url),
              let html = String(data: data, encoding: .utf8) else { return [] }
        let navDir = (navPath as NSString).deletingLastPathComponent
        var items: [TOCItem] = []
        // 提取 <a href="...">标题</a>，层级按嵌套 <ol> 粗估为 0（第一版够用）
        let pattern = #"<a[^>]+href="([^"]+)"[^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let nsHTML = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) {
            let href = nsHTML.substring(with: match.range(at: 1))
            var text = nsHTML.substring(with: match.range(at: 2))
            text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            text = decodeEntities(text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !href.hasPrefix("http") else { continue }
            let decoded = href.removingPercentEncoding ?? href
            let joined = navDir.isEmpty ? decoded : navDir + "/" + decoded
            // fragment 单独保留
            let pieces = joined.components(separatedBy: "#")
            var resolved = normalizePath(pieces[0])
            if pieces.count > 1 { resolved += "#" + pieces[1] }
            items.append(TOCItem(title: text, href: resolved, level: 0))
        }
        return items
    }

    private static func parseNCX(extractedRoot: URL, ncxPath: String) -> [TOCItem] {
        let url = extractedRoot.appendingPathComponent(ncxPath)
        guard let data = try? Data(contentsOf: url) else { return [] }
        let ncxDir = (ncxPath as NSString).deletingLastPathComponent
        let elements = SimpleXMLParser().parse(data)
        // navPoint 内含 navLabel>text 与 content src，结束顺序为内层先结束，
        // 这里用出现顺序近似：收集 text 与 src 配对
        var items: [TOCItem] = []
        var pendingTitle: String?
        for element in elements {
            let name = element.name.components(separatedBy: ":").last ?? element.name
            if name == "text", pendingTitle == nil, !element.text.isEmpty {
                pendingTitle = element.text
            } else if name == "content", let src = element.attributes["src"] {
                let decoded = src.removingPercentEncoding ?? src
                let joined = ncxDir.isEmpty ? decoded : ncxDir + "/" + decoded
                let pieces = joined.components(separatedBy: "#")
                var resolved = normalizePath(pieces[0])
                if pieces.count > 1 { resolved += "#" + pieces[1] }
                items.append(TOCItem(title: pendingTitle ?? "章节", href: resolved, level: 0))
                pendingTitle = nil
            }
        }
        return items
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}
