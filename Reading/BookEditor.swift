import Foundation
import Compression

/// 书籍文本编辑：只改正文文本节点（标签外文字），不碰标签/属性/脚本。
/// 改前把原文件备份到 backups/（只留最早一份），可一键还原；导出为标准 EPUB。
nonisolated enum BookEditor {

    struct Hit: Identifiable {
        let id = UUID()
        let file: String
        let count: Int
        let context: String
    }

    // MARK: - 备份

    static func backupRoot(for extracted: URL) -> URL {
        extracted.deletingLastPathComponent().appendingPathComponent("backups")
    }

    static func hasBackups(extracted: URL) -> Bool {
        FileManager.default.fileExists(atPath: backupRoot(for: extracted).path)
    }

    private static func backup(_ file: URL, extracted: URL) {
        let rel = file.path.replacingOccurrences(of: extracted.path + "/", with: "")
        let dest = backupRoot(for: extracted).appendingPathComponent(rel)
        guard !FileManager.default.fileExists(atPath: dest.path) else { return }
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? FileManager.default.copyItem(at: file, to: dest)
    }

    @discardableResult
    static func restore(extracted: URL) -> Int {
        let root = backupRoot(for: extracted)
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return 0 }
        var restored = 0
        for case let file as URL in files where !file.hasDirectoryPath {
            let rel = file.path.replacingOccurrences(of: root.path + "/", with: "")
            let dest = extracted.appendingPathComponent(rel)
            try? FileManager.default.removeItem(at: dest)
            if (try? FileManager.default.copyItem(at: file, to: dest)) != nil { restored += 1 }
        }
        try? FileManager.default.removeItem(at: root)
        return restored
    }

    // MARK: - 文本段扫描

    /// 把 XHTML 切成 (是否标签, 内容) 段；script/style 内容按标签处理不编辑
    private static func segments(_ source: String) -> [(tag: Bool, text: String)] {
        var result: [(Bool, String)] = []
        var rest = Substring(source)
        var inRaw = false
        while let lt = rest.firstIndex(of: "<") {
            if lt > rest.startIndex { result.append((inRaw, String(rest[..<lt]))) }
            let tail = rest[lt...]
            // 注释 / CDATA / 处理指令整段按标签处理
            let terminators = [("<!--", "-->"), ("<![CDATA[", "]]>"), ("<?", "?>")]
            if let (open, close) = terminators.first(where: { tail.hasPrefix($0.0) }),
               let end = tail.range(of: close) {
                _ = open
                result.append((true, String(tail[..<end.upperBound])))
                rest = tail[end.upperBound...]
                continue
            }
            // 普通标签：跳过属性引号内的 >
            var index = tail.index(after: lt)
            var quote: Character?
            var gt: String.Index?
            while index < tail.endIndex {
                let ch = tail[index]
                if let q = quote {
                    if ch == q { quote = nil }
                } else if ch == "\"" || ch == "'" {
                    quote = ch
                } else if ch == ">" {
                    gt = index
                    break
                }
                index = tail.index(after: index)
            }
            guard let gt else {
                result.append((true, String(tail)))
                return result
            }
            let tag = String(tail[...gt])
            result.append((true, tag))
            let lower = tag.lowercased()
            if lower.hasPrefix("<script") || lower.hasPrefix("<style") { inRaw = true }
            if lower.hasPrefix("</script") || lower.hasPrefix("</style") { inRaw = false }
            rest = tail[tail.index(after: gt)...]
        }
        if !rest.isEmpty { result.append((inRaw, String(rest))) }
        return result
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func xhtmlFiles(_ extracted: URL) -> [URL] {
        guard let files = FileManager.default.enumerator(at: extracted, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { $0 as? URL }
            .filter { ["xhtml", "html", "htm"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.path < $1.path }
    }

    // MARK: - 全书查找替换

    static func preview(extracted: URL, find: String) -> [Hit] {
        guard !find.isEmpty else { return [] }
        let needle = escape(find)
        var hits: [Hit] = []
        for file in xhtmlFiles(extracted) {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            var count = 0
            var context = ""
            for segment in segments(source) where !segment.tag {
                let parts = segment.text.components(separatedBy: needle)
                if parts.count > 1 {
                    count += parts.count - 1
                    if context.isEmpty {
                        let plain = segment.text
                            .replacingOccurrences(of: "&amp;", with: "&")
                            .replacingOccurrences(of: "&lt;", with: "<")
                            .replacingOccurrences(of: "&gt;", with: ">")
                            .replacingOccurrences(of: "&nbsp;", with: " ")
                        if let range = plain.range(of: find) {
                            let start = plain.index(range.lowerBound, offsetBy: -18,
                                                    limitedBy: plain.startIndex) ?? plain.startIndex
                            let end = plain.index(range.upperBound, offsetBy: 18,
                                                  limitedBy: plain.endIndex) ?? plain.endIndex
                            context = "…" + plain[start..<end].replacingOccurrences(of: "\n", with: " ") + "…"
                        }
                    }
                }
            }
            if count > 0 {
                hits.append(Hit(file: file.lastPathComponent, count: count, context: context))
            }
        }
        return hits
    }

    @discardableResult
    static func replaceAll(extracted: URL, find: String, with replacement: String) -> Int {
        guard !find.isEmpty else { return 0 }
        let needle = escape(find)
        let value = escape(replacement)
        var total = 0
        for file in xhtmlFiles(extracted) {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            var changed = 0
            let rebuilt = segments(source).map { segment -> String in
                guard !segment.tag else { return segment.text }
                let parts = segment.text.components(separatedBy: needle)
                changed += parts.count - 1
                return parts.joined(separator: value)
            }.joined()
            if changed > 0 {
                backup(file, extracted: extracted)
                try? rebuilt.write(to: file, atomically: true, encoding: .utf8)
                total += changed
            }
        }
        return total
    }

    // MARK: - 选字编辑（单处，靠前后文定位）

    @discardableResult
    static func editOnce(extracted: URL, chapterPath: String, quote: String,
                         prefix: String, suffix: String, replacement: String) -> Bool {
        let file = extracted.appendingPathComponent(chapterPath)
        guard !quote.isEmpty, let source = try? String(contentsOf: file, encoding: .utf8) else { return false }
        let needle = escape(quote)
        let value = escape(replacement)
        let segs = segments(source)
        // 先数总出现次数：只出现一次时不校验上下文
        let total = segs.filter { !$0.tag }
            .reduce(0) { $0 + $1.text.components(separatedBy: needle).count - 1 }
        var done = false
        let rebuilt = segs.map { segment -> String in
            guard !segment.tag, !done else { return segment.text }
            var text = segment.text
            var searchFrom = text.startIndex
            while let range = text.range(of: needle, range: searchFrom..<text.endIndex) {
                if total == 1 {
                    text.replaceSubrange(range, with: value)
                    done = true
                    break
                }
                let before = String(text[..<range.lowerBound].suffix(32))
                let after = String(text[range.upperBound...].prefix(32))
                func tail(_ s: String, _ n: Int) -> String {
                    escape(String(s.filter { !$0.isWhitespace }.suffix(n)))
                }
                func head(_ s: String, _ n: Int) -> String {
                    escape(String(s.filter { !$0.isWhitespace }.prefix(n)))
                }
                let beforePlain = before.filter { !$0.isWhitespace }
                let afterPlain = after.filter { !$0.isWhitespace }
                let prefixOK = prefix.isEmpty || beforePlain.hasSuffix(tail(prefix, 8))
                let suffixOK = suffix.isEmpty || afterPlain.hasPrefix(head(suffix, 8))
                if prefixOK && suffixOK {
                    text.replaceSubrange(range, with: value)
                    done = true
                    break
                }
                searchFrom = range.upperBound
            }
            return text
        }.joined()
        guard done else { return false }
        backup(file, extracted: extracted)
        try? rebuilt.write(to: file, atomically: true, encoding: .utf8)
        return true
    }

    // MARK: - 导出 EPUB

    static func exportEPUB(extracted: URL, title: String) throws -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-") + "（已编辑）.epub"
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: destination)
        guard let files = FileManager.default.enumerator(at: extracted, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw CocoaError(.fileNoSuchFile)
        }
        var entries: [(path: String, url: URL)] = []
        for case let file as URL in files {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let rel = file.path.replacingOccurrences(of: extracted.path + "/", with: "")
            if rel.hasPrefix(".") || rel.contains("/.") { continue }
            entries.append((rel, file))
        }
        entries.sort { a, b in
            if a.path == "mimetype" { return true }
            if b.path == "mimetype" { return false }
            return a.path < b.path
        }
        var zip = Data()
        var central = Data()
        for entry in entries {
            let data = try Data(contentsOf: entry.url)
            let store = entry.path == "mimetype"
            let payload = store ? data : (deflate(data) ?? data)
            let method: UInt16 = (!store && payload.count < data.count) ? 8 : 0
            let body = method == 8 ? payload : data
            let crc = crc32(data)
            let nameBytes = Data(entry.path.utf8)
            let offset = UInt32(zip.count)
            zip.append(le32(0x04034b50)); zip.append(le16(20)); zip.append(le16(0x0800))
            zip.append(le16(method)); zip.append(le16(0)); zip.append(le16(0x21))
            zip.append(le32(crc)); zip.append(le32(UInt32(body.count))); zip.append(le32(UInt32(data.count)))
            zip.append(le16(UInt16(nameBytes.count))); zip.append(le16(0))
            zip.append(nameBytes); zip.append(body)
            central.append(le32(0x02014b50)); central.append(le16(20)); central.append(le16(20))
            central.append(le16(0x0800)); central.append(le16(method)); central.append(le16(0)); central.append(le16(0x21))
            central.append(le32(crc)); central.append(le32(UInt32(body.count))); central.append(le32(UInt32(data.count)))
            central.append(le16(UInt16(nameBytes.count)))
            central.append(le16(0)); central.append(le16(0)); central.append(le16(0)); central.append(le16(0))
            central.append(le32(0)); central.append(le32(offset))
            central.append(nameBytes)
        }
        let centralOffset = UInt32(zip.count)
        zip.append(central)
        zip.append(le32(0x06054b50)); zip.append(le16(0)); zip.append(le16(0))
        zip.append(le16(UInt16(entries.count))); zip.append(le16(UInt16(entries.count)))
        zip.append(le32(UInt32(central.count))); zip.append(le32(centralOffset)); zip.append(le16(0))
        try zip.write(to: destination, options: .atomic)
        return destination
    }

    private static func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }

    /// raw deflate（zip 方法 8）：Compression 的 zlib 输出去掉 2 字节头与 4 字节 Adler 尾
    private static func deflate(_ data: Data) -> Data? {
        guard data.count > 16 else { return nil }
        let capacity = data.count + 64
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), capacity,
                                          src.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 6 else { return nil }
        return output.subdata(in: 2..<(written - 4))
    }
}

/// 全文搜索：后台扫描 spine 章节纯文本，按章分组返回上下文
nonisolated enum BookSearch {
    struct Result: Identifiable {
        let id = UUID()
        let chapterPath: String
        let chapterTitle: String
        let offset: Int          // 章内纯文本字符偏移，供阅读页定位
        let before: String
        let match: String
        let after: String
    }

    static func search(extracted: URL, chapters: [(path: String, title: String)],
                       query: String, limit: Int = 500) -> [Result] {
        guard !query.isEmpty else { return [] }
        var results: [Result] = []
        for chapter in chapters {
            if results.count >= limit { break }
            let file = extracted.appendingPathComponent(chapter.path)
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let text = plainText(source)
            var from = text.startIndex
            while let range = text.range(of: query, range: from..<text.endIndex) {
                let offset = text.distance(from: text.startIndex, to: range.lowerBound)
                let start = text.index(range.lowerBound, offsetBy: -28, limitedBy: text.startIndex) ?? text.startIndex
                let end = text.index(range.upperBound, offsetBy: 28, limitedBy: text.endIndex) ?? text.endIndex
                results.append(Result(
                    chapterPath: chapter.path, chapterTitle: chapter.title, offset: offset,
                    before: clean(String(text[start..<range.lowerBound])),
                    match: query,
                    after: clean(String(text[range.upperBound..<end]))))
                if results.count >= limit { break }
                from = range.upperBound
            }
        }
        return results
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// 与阅读页 JS 文本节点拼接口径一致：body 内去标签、解实体、保留空白
    static func plainText(_ source: String) -> String {
        var body = source
        if let start = body.range(of: "<body", options: .caseInsensitive),
           let open = body.range(of: ">", range: start.lowerBound..<body.endIndex) {
            body = String(body[open.upperBound...])
        }
        if let end = body.range(of: "</body>", options: .caseInsensitive) {
            body = String(body[..<end.lowerBound])
        }
        var text = ""
        var rest = Substring(body)
        var inRaw = false
        while let lt = rest.firstIndex(of: "<") {
            if !inRaw { text += rest[..<lt] }
            guard let gt = rest[lt...].firstIndex(of: ">") else { break }
            let tag = rest[lt...gt].lowercased()
            if tag.hasPrefix("<script") || tag.hasPrefix("<style") { inRaw = true }
            if tag.hasPrefix("</script") || tag.hasPrefix("</style") { inRaw = false }
            rest = rest[rest.index(after: gt)...]
        }
        if !inRaw { text += rest }
        return text
            .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
