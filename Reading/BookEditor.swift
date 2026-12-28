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

    /// 目录下所有文件的相对路径。用 atPath 版枚举器直接拿相对路径：
    /// URL 版在真机上返回 /private/var/…，和传入的 /var/… 对不上，字符串截取会得到错误路径。
    private static func relativeFiles(_ root: URL) -> [String] {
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

    // MARK: - 源码与正文的对应表

    /// 把 XHTML 解成和阅读页 DOM 一致的正文（UTF-16），并记下每个字在源码里的范围。
    /// 这样实体（&#x3000; &ldquo; 等）、换行和跨标签的选区都能定位。
    nonisolated struct TextMap {
        let source: [UInt16]
        let text: [UInt16]
        let starts: [Int]
        let ends: [Int]
        let runs: [Int]          // 所在文本段编号；script/style 里为 -1
        let blankRuns: Set<Int>  // 只有空白的段（段落之间的缩进换行）

        private static let entities: [String: UInt32] = [
            "amp": 38, "lt": 60, "gt": 62, "quot": 34, "apos": 39, "nbsp": 160, "ensp": 8194, "emsp": 8195,
            "thinsp": 8201, "ldquo": 8220, "rdquo": 8221, "lsquo": 8216, "rsquo": 8217, "mdash": 8212,
            "ndash": 8211, "hellip": 8230, "middot": 183, "bull": 8226, "copy": 169, "reg": 174,
            "trade": 8482, "times": 215, "laquo": 171, "raquo": 187, "deg": 176, "yen": 165,
        ]

        init(_ string: String) {
            // 全用局部变量累积，最后一次性赋给属性
            let source = Array(string.utf16)
            let count = source.count
            var text: [UInt16] = [], starts: [Int] = [], ends: [Int] = [], runs: [Int] = []
            var blankRuns = Set<Int>()
            var i = 0, run = 0
            var runHasText = false, raw = false
            var inBody = string.range(of: "<body", options: .caseInsensitive) == nil

            func matches(_ word: String, at index: Int) -> Bool {
                var j = index
                for unit in word.utf16 {
                    guard j < count else { return false }
                    var c = source[j]
                    if c >= 65, c <= 90 { c += 32 }
                    if c != unit { return false }
                    j += 1
                }
                return true
            }
            func skip(past word: String, from index: Int) -> Int {
                var j = index
                while j < count, !matches(word, at: j) { j += 1 }
                return min(count, j + word.utf16.count)
            }
            func isTag(_ name: String, at index: Int) -> Bool {
                guard matches(name, at: index) else { return false }
                let next = index + name.utf16.count
                guard next < count else { return true }
                return [32, 9, 10, 13, 47, 62].contains(source[next])
            }
            func endRun() {
                if !raw, !runHasText, !runs.isEmpty, runs[runs.count - 1] == run { blankRuns.insert(run) }
                run += 1
                runHasText = false
            }
            func append(_ scalar: UInt32, _ from: Int, _ to: Int) {
                guard let value = Unicode.Scalar(scalar) else { return }
                for unit in Character(value).utf16 {
                    text.append(unit)
                    starts.append(from)
                    ends.append(to)
                    runs.append(raw ? -1 : run)
                }
                if ![32, 9, 10, 13, 160, 0x3000].contains(scalar) { runHasText = true }
            }

            while i < count {
                let c = source[i]
                if c == 60 {   // <
                    endRun()
                    if matches("<!--", at: i) { i = skip(past: "-->", from: i + 4); continue }
                    if matches("<![cdata[", at: i) { i = skip(past: "]]>", from: i + 9); continue }
                    if matches("<?", at: i) { i = skip(past: "?>", from: i + 2); continue }
                    var j = i + 1
                    var quote: UInt16 = 0
                    while j < count {
                        let d = source[j]
                        if quote != 0 { if d == quote { quote = 0 } }
                        else if d == 34 || d == 39 { quote = d }
                        else if d == 62 { break }
                        j += 1
                    }
                    let selfClosing = j > 0 && j < count && source[j - 1] == 47
                    if isTag("<body", at: i) { inBody = true }
                    if isTag("</body", at: i) { inBody = false }
                    if !selfClosing, isTag("<script", at: i) || isTag("<style", at: i) { raw = true }
                    if isTag("</script", at: i) || isTag("</style", at: i) { raw = false }
                    i = j + 1
                    continue
                }
                if !inBody { i += 1; continue }
                if c == 38 {   // &
                    var j = i + 1
                    while j < count, j - i <= 10, source[j] != 59, source[j] != 60, source[j] != 38 { j += 1 }
                    if j < count, source[j] == 59 {
                        let name = String(decoding: source[(i + 1)..<j], as: UTF16.self)
                        var value = Self.entities[name]
                        if name.hasPrefix("#x") || name.hasPrefix("#X") {
                            value = UInt32(name.dropFirst(2), radix: 16)
                        } else if name.hasPrefix("#") {
                            value = UInt32(name.dropFirst())
                        }
                        if let value, Unicode.Scalar(value) != nil {
                            append(value, i, j + 1)
                            i = j + 1
                            continue
                        }
                    }
                }
                if c == 13 {   // XML 解析器把 \r\n 和 \r 都变成 \n
                    let next = (i + 1 < count && source[i + 1] == 10) ? i + 2 : i + 1
                    append(10, i, next)
                    i = next
                    continue
                }
                if c >= 0xD800, c < 0xDC00, i + 1 < count {
                    let scalar = 0x10000 + (UInt32(c - 0xD800) << 10) + UInt32(source[i + 1] &- 0xDC00)
                    append(scalar, i, i + 2)
                    i += 2
                    continue
                }
                append(UInt32(c), i, i + 1)
                i += 1
            }
            endRun()
            self.source = source
            self.text = text
            self.starts = starts
            self.ends = ends
            self.runs = runs
            self.blankRuns = blankRuns
        }

        func find(_ needle: [UInt16]) -> [Int] {
            guard let first = needle.first, needle.count <= text.count else { return [] }
            var result: [Int] = []
            var i = 0
            while i <= text.count - needle.count {
                if text[i] == first, text[i..<(i + needle.count)].elementsEqual(needle) {
                    result.append(i)
                    i += needle.count
                } else {
                    i += 1
                }
            }
            return result
        }

        /// 与阅读页高亮定位同一口径：前后文最吻合，其次离原偏移最近
        func locate(_ quote: [UInt16], prefix: [UInt16], suffix: [UInt16], near: Int) -> Int? {
            func score(_ i: Int) -> Int {
                var n = 0
                while n < prefix.count, i - 1 - n >= 0, text[i - 1 - n] == prefix[prefix.count - 1 - n] { n += 1 }
                var m = 0
                let end = i + quote.count
                while m < suffix.count, end + m < text.count, text[end + m] == suffix[m] { m += 1 }
                return n + m
            }
            // 逐位查找（允许重叠），避免“哈哈哈”这类漏掉正确位置
            guard let first = quote.first, quote.count <= text.count else { return nil }
            var best: (index: Int, score: Int, distance: Int)?
            for i in 0...(text.count - quote.count)
            where text[i] == first && text[i..<(i + quote.count)].elementsEqual(quote) {
                let candidate = (index: i, score: score(i), distance: abs(i - near))
                if best == nil || candidate.score > best!.score
                    || (candidate.score == best!.score && candidate.distance < best!.distance) {
                    best = candidate
                }
            }
            return best?.index
        }

        static func escaped<S: Collection>(_ units: S) -> [UInt16] where S.Element == UInt16 {
            var out: [UInt16] = []
            for unit in units {
                switch unit {
                case 38: out += Array("&amp;".utf16)
                case 60: out += Array("&lt;".utf16)
                case 62: out += Array("&gt;".utf16)
                default: out.append(unit)
                }
            }
            return out
        }

        /// 把正文 range 改成 replacement。只动两者不同的中间部分，前后相同的字和标签原样保留。
        /// 改动跨标签时，新文字放进第一段，其余段只删字，标签都不动。
        func replacing(_ range: Range<Int>, with replacement: [UInt16]) -> [UInt16]? {
            let old = Array(text[range])
            let limit = min(old.count, replacement.count)
            var head = 0
            while head < limit, old[head] == replacement[head] { head += 1 }
            var tail = 0
            while tail < limit - head, old[old.count - 1 - tail] == replacement[replacement.count - 1 - tail] { tail += 1 }
            if head > 0, UTF16.isLeadSurrogate(old[head - 1]) { head -= 1 }
            if tail > 0, UTF16.isTrailSurrogate(old[old.count - tail]) { tail -= 1 }

            let from = range.lowerBound + head, to = range.upperBound - tail
            let insert = Self.escaped(replacement[head..<(replacement.count - tail)])
            var cuts: [Range<Int>] = []
            var target: Int?
            for i in from..<to {
                if runs[i] < 0 { return nil }
                if target == nil, !blankRuns.contains(runs[i]) { target = starts[i] }
                if let last = cuts.last, last.upperBound >= starts[i] {
                    cuts[cuts.count - 1] = last.lowerBound..<max(last.upperBound, ends[i])
                } else {
                    cuts.append(starts[i]..<ends[i])
                }
            }
            if target == nil {   // 纯插入
                if from < range.upperBound { target = starts[from] }
                else if from > 0 { target = ends[from - 1] }
            }
            guard let target else { return nil }

            var result = source
            var inserted = insert.isEmpty
            for cut in cuts.reversed() {
                if !inserted, cut.lowerBound == target {
                    result.replaceSubrange(cut, with: insert)
                    inserted = true
                } else {
                    result.removeSubrange(cut)
                }
            }
            if !inserted { result.insert(contentsOf: insert, at: target) }
            return result
        }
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

    // MARK: - 导出 EPUB

    static func exportEPUB(extracted: URL, title: String) throws -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-") + "（已编辑）.epub"
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: destination)
        var entries: [(path: String, url: URL)] = relativeFiles(extracted)
            .filter { !$0.hasPrefix(".") && !$0.contains("/.") }
            .map { ($0, extracted.appendingPathComponent($0)) }
        guard !entries.isEmpty else { throw CocoaError(.fileNoSuchFile) }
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

    /// zip 方法 8。Apple 的 COMPRESSION_ZLIB 输出本身就是 raw deflate，没有 zlib 头尾，原样使用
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
        guard written > 0 else { return nil }
        return output.prefix(written)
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
            guard let source = BookEditor.readSource(file)?.text else { continue }
            let map = BookEditor.TextMap(source)
            let needle = Array(query.utf16)
            // 偏移按 UTF-16 计，和阅读页 JS 一致
            for offset in map.find(needle) {
                let end = offset + needle.count
                results.append(Result(
                    chapterPath: chapter.path, chapterTitle: chapter.title, offset: offset,
                    before: clean(String(decoding: map.text[max(0, offset - 28)..<offset], as: UTF16.self)),
                    match: query,
                    after: clean(String(decoding: map.text[end..<min(map.text.count, end + 28)], as: UTF16.self))))
                if results.count >= limit { break }
            }
        }
        return results
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}
