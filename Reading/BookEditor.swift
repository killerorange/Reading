import Foundation

/// 书籍文本编辑：只改正文文本节点（标签外文字），不碰标签/属性/脚本。
/// 改前把原文件备份到 backups/（只留最早一份），可一键还原。
/// 正文对应表见 BookTextMap.swift，导出见 EPUBExporter.swift。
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

    /// 目录下所有文件的相对路径。用 atPath 版枚举器直接拿相对路径：
    /// URL 版在真机上返回 /private/var/…，和传入的 /var/… 对不上，字符串截取会得到错误路径。
    static func relativeFiles(_ root: URL) -> [String] {
        guard let items = FileManager.default.enumerator(atPath: root.path) else { return [] }
        return items.compactMap { $0 as? String }.filter { rel in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(rel).path,
                                                  isDirectory: &isDirectory) && !isDirectory.boolValue
        }.sorted()
    }

    private static func backup(_ rel: String, extracted: URL) {
        let fm = FileManager.default
        let dest = backupRoot(for: extracted).appendingPathComponent(rel)
        guard !fm.fileExists(atPath: dest.path) else { return }
        try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.copyItem(at: extracted.appendingPathComponent(rel), to: dest)
    }

    @discardableResult
    static func restore(extracted: URL) -> Int {
        let fm = FileManager.default
        let root = backupRoot(for: extracted)
        // 同一文件可能有两份备份（旧版本把路径写成了 privateOEBPS/…）。
        // 按修改时间从新到旧覆盖，最后留下的是最早的原文。
        let backups = relativeFiles(root).map { rel -> (source: URL, target: String, date: Date) in
            let source = root.appendingPathComponent(rel)
            var target = rel
            if rel.hasPrefix("private"), !fm.fileExists(atPath: extracted.appendingPathComponent(rel).path) {
                target = String(rel.dropFirst("private".count))
            }
            let date = (try? fm.attributesOfItem(atPath: source.path)[.modificationDate]) as? Date
            return (source, target, date ?? .distantPast)
        }.sorted { $0.date > $1.date }

        var restored = Set<String>()
        var failed = false
        for item in backups {
            let dest = extracted.appendingPathComponent(item.target)
            guard fm.fileExists(atPath: dest.path) else { continue }
            do {
                try Data(contentsOf: item.source).write(to: dest, options: .atomic)
                restored.insert(item.target)
            } catch {
                failed = true
            }
        }
        if !failed { try? fm.removeItem(at: root) }
        return restored.count
    }

    /// 读章节文件，记住编码，写回时沿用
    static func readSource(_ file: URL) -> (text: String, encoding: String.Encoding)? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let bom = data.prefix(2)
        let candidates: [String.Encoding] = (bom == Data([0xFF, 0xFE]) || bom == Data([0xFE, 0xFF]))
            ? [.utf16] : [.utf8, gbk]
        for encoding in candidates {
            if let text = String(data: data, encoding: encoding) { return (text, encoding) }
        }
        return nil
    }

    private static func write(_ units: [UInt16], rel: String, extracted: URL,
                              encoding: String.Encoding) -> Bool {
        guard let data = String(decoding: units, as: UTF16.self).data(using: encoding) else { return false }
        backup(rel, extracted: extracted)
        do {
            try data.write(to: extracted.appendingPathComponent(rel), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func xhtmlFiles(_ extracted: URL) -> [String] {
        relativeFiles(extracted).filter {
            ["xhtml", "html", "htm"].contains(($0 as NSString).pathExtension.lowercased())
        }
    }

    /// 查找替换只匹配同一文本段内的文字，不会跨段落拼出命中
    private static func matches(_ map: TextMap, _ needle: [UInt16]) -> [Int] {
        map.find(needle).filter { i in
            map.runs[i] >= 0 && map.runs[i] == map.runs[i + needle.count - 1]
        }
    }

    // MARK: - 全书查找替换

    static func preview(extracted: URL, find: String) -> [Hit] {
        guard !find.isEmpty else { return [] }
        let needle = Array(find.utf16)
        var hits: [Hit] = []
        for rel in xhtmlFiles(extracted) {
            guard let source = readSource(extracted.appendingPathComponent(rel)) else { continue }
            let map = TextMap(source.text)
            let found = matches(map, needle)
            guard let first = found.first else { continue }
            let slice = map.text[max(0, first - 18)..<min(map.text.count, first + needle.count + 18)]
            let context = String(decoding: slice, as: UTF16.self).replacingOccurrences(of: "\n", with: " ")
            hits.append(Hit(file: (rel as NSString).lastPathComponent, count: found.count,
                            context: "…" + context + "…"))
        }
        return hits
    }

    @discardableResult
    static func replaceAll(extracted: URL, find: String, with replacement: String) -> Int {
        guard !find.isEmpty else { return 0 }
        let needle = Array(find.utf16)
        let value = TextMap.escaped(Array(replacement.utf16))
        var total = 0
        for rel in xhtmlFiles(extracted) {
            guard let source = readSource(extracted.appendingPathComponent(rel)) else { continue }
            let map = TextMap(source.text)
            let found = matches(map, needle)
            guard !found.isEmpty else { continue }
            var units = map.source
            for i in found.reversed() {
                units.replaceSubrange(map.starts[i]..<map.ends[i + needle.count - 1], with: value)
            }
            if write(units, rel: rel, extracted: extracted, encoding: source.encoding) { total += found.count }
        }
        return total
    }

    // MARK: - 选字编辑（单处）

    @discardableResult
    static func editOnce(extracted: URL, chapterPath: String, quote: String,
                         prefix: String, suffix: String, textStart: Int, replacement: String) -> Bool {
        guard !quote.isEmpty,
              let source = readSource(extracted.appendingPathComponent(chapterPath)) else { return false }
        let map = TextMap(source.text)
        let needle = Array(quote.utf16)
        guard let start = map.locate(needle, prefix: Array(prefix.utf16), suffix: Array(suffix.utf16),
                                     near: textStart) else { return false }
        // 编辑框保存时会去掉首尾空白（含段首全角空格），这里补回去
        var value = replacement
        if !value.isEmpty {
            let lead = String(quote.prefix { $0.isWhitespace })
            let trail = String(String(quote.reversed().prefix { $0.isWhitespace }).reversed())
            if value.first?.isWhitespace != true { value = lead + value }
            if value.last?.isWhitespace != true { value += trail }
        }
        if value == quote { return true }
        guard let units = map.replacing(start..<(start + needle.count), with: Array(value.utf16)) else {
            return false
        }
        return write(units, rel: chapterPath, extracted: extracted, encoding: source.encoding)
    }
}
