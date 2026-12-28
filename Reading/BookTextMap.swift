import Foundation

extension BookEditor {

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
}
