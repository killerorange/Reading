import Foundation

/// 解析已解压的 EPUB 目录：container.xml → OPF → nav / NCX。
nonisolated enum EPUBParser {
    private struct Item {
        let path: String
        let type: String
        let properties: String
    }

    static func parse(root: URL, key: String) throws -> EPUBBook {
        let container = try xml(root, "META-INF/container.xml")
        guard let opfPath = container.first("rootfile")?.attributes["full-path"] else {
            throw EPUBError.missing("rootfile")
        }
        let opf = try xml(root, opfPath)

        var manifest: [String: Item] = [:]
        for node in opf.first("manifest")?.children ?? [] where node.name == "item" {
            guard let id = node.attributes["id"], let href = node.attributes["href"] else { continue }
            manifest[id] = Item(path: resolve(href, from: opfPath).path,
                                type: node.attributes["media-type"] ?? "",
                                properties: node.attributes["properties"] ?? "")
        }

        let spineNode = opf.first("spine")
        let spine: [EPUBSpineItem] = (spineNode?.children ?? []).compactMap { ref in
            guard let id = ref.attributes["idref"], let item = manifest[id] else { return nil }
            return EPUBSpineItem(path: item.path, properties: ref.attributes["properties"] ?? "")
        }
        guard !spine.isEmpty else { throw EPUBError.emptySpine }

        let metadata = opf.first("metadata")
        let title = metadata?.first("title")?.deepText.trimmed ?? ""
        let author = metadata?.first("creator")?.deepText.trimmed ?? ""

        var cover = manifest.values.first { $0.properties.contains("cover-image") }
        if cover == nil,
           let id = metadata?.all("meta").first(where: { $0.attributes["name"] == "cover" })?.attributes["content"] {
            cover = manifest[id]
        }

        var toc: [(String, String, String?, Int)] = []
        if let nav = manifest.values.first(where: { $0.properties.split(separator: " ").contains("nav") }),
           let doc = try? xml(root, nav.path) {
            toc = parseNav(doc, base: nav.path)
        }
        if toc.isEmpty {
            let ncx = spineNode?.attributes["toc"].flatMap { manifest[$0] }
                ?? manifest.values.first { $0.type == "application/x-dtbncx+xml" }
            if let ncx, let doc = try? xml(root, ncx.path), let map = doc.first("navMap") {
                parseNCX(map, base: ncx.path, depth: 0, into: &toc)
            }
        }
        let entries = toc.enumerated().map { i, t in
            EPUBTOCEntry(id: i, title: t.0, path: t.1, fragment: t.2, depth: t.3)
        }

        return EPUBBook(key: key, rootURL: root,
                        title: title.isEmpty ? "未命名" : title, author: author,
                        coverURL: cover.map { root.appendingPathComponent($0.path) },
                        spine: spine, toc: entries)
    }

    // MARK: - 目录

    private static func parseNav(_ doc: XMLNode, base: String) -> [(String, String, String?, Int)] {
        let navs = doc.all("nav")
        guard let nav = navs.first(where: { ($0.attributes["epub:type"] ?? "").contains("toc") }) ?? navs.first
        else { return [] }
        var result: [(String, String, String?, Int)] = []
        func walk(_ node: XMLNode, depth: Int) {
            for child in node.children {
                if child.name == "a", let href = child.attributes["href"] {
                    let target = resolve(href, from: base)
                    result.append((child.deepText.trimmed, target.path, target.fragment, max(0, depth - 1)))
                } else {
                    walk(child, depth: child.name == "ol" ? depth + 1 : depth)
                }
            }
        }
        walk(nav, depth: 0)
        return result
    }

    private static func parseNCX(_ node: XMLNode, base: String, depth: Int,
                                 into result: inout [(String, String, String?, Int)]) {
        for point in node.children where point.name == "navPoint" {
            let label = point.children.first { $0.name == "navLabel" }?.deepText.trimmed ?? ""
            if let src = point.children.first(where: { $0.name == "content" })?.attributes["src"] {
                let target = resolve(src, from: base)
                result.append((label, target.path, target.fragment, depth))
            }
            parseNCX(point, base: base, depth: depth + 1, into: &result)
        }
    }

    // MARK: - 路径与 XML

    static func resolve(_ href: String, from base: String) -> (path: String, fragment: String?) {
        let pieces = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(pieces[0])
        let fragment = pieces.count > 1 ? (String(pieces[1]).removingPercentEncoding ?? String(pieces[1])) : nil
        if rawPath.isEmpty { return (base, fragment) }
        var stack = base.split(separator: "/").dropLast().map(String.init)
        for part in (rawPath.removingPercentEncoding ?? rawPath).split(separator: "/") {
            if part == ".." { _ = stack.popLast() }
            else if part != "." { stack.append(String(part)) }
        }
        return (stack.joined(separator: "/"), fragment)
    }

    private static func xml(_ root: URL, _ path: String) throws -> XMLNode {
        guard var data = try? Data(contentsOf: root.appendingPathComponent(path)) else {
            throw EPUBError.missing(path)
        }
        // XMLParser 不认识 HTML 实体
        if let text = String(data: data, encoding: .utf8), text.contains("&nbsp;") {
            data = Data(text.replacingOccurrences(of: "&nbsp;", with: "&#160;").utf8)
        }
        let builder = XMLTreeBuilder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = builder
        if !parser.parse() && builder.root.children.isEmpty { throw EPUBError.missing(path + "（XML 错误）") }
        return builder.root
    }
}

nonisolated final class XMLNode {
    let name: String
    let attributes: [String: String]
    var children: [XMLNode] = []
    /// 文本节点的内容（name == "#text"）
    var text = ""

    init(name: String, attributes: [String: String] = [:]) {
        self.name = name
        self.attributes = attributes
    }

    var deepText: String {
        name == "#text" ? text : children.map(\.deepText).joined()
    }

    func first(_ n: String) -> XMLNode? {
        for c in children {
            if c.name == n { return c }
            if let found = c.first(n) { return found }
        }
        return nil
    }

    func all(_ n: String) -> [XMLNode] {
        children.flatMap { ($0.name == n ? [$0] : []) + $0.all(n) }
    }
}

private nonisolated final class XMLTreeBuilder: NSObject, XMLParserDelegate {
    let root = XMLNode(name: "#root")
    private var stack: [XMLNode] = []

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let node = XMLNode(name: elementName, attributes: attributeDict)
        (stack.last ?? root).children.append(node)
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        _ = stack.popLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard let parent = stack.last else { return }
        if let last = parent.children.last, last.name == "#text" {
            last.text += string
        } else {
            let node = XMLNode(name: "#text")
            node.text = string
            parent.children.append(node)
        }
    }
}

extension String {
    nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
