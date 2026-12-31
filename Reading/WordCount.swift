import Foundation

/// 阅读字数：按章节累计（已读章节字数 + 当前章字数 × 章内页比例）。
/// 章节字数后台计算一次并缓存到 wordcounts.json，内容指纹变化（编辑/查找替换）自动重算。
enum WordCount {
    private struct Entry: Codable {
        var fingerprint: String
        var chapters: [Int]
    }

    /// 上次结果快照，打开页面先显示这个，后台再刷新
    static var cachedTotalText: String? {
        UserDefaults.standard.string(forKey: "wordcount.totalText")
    }

    static func totalWords(for books: [Book], documentsURL: URL? = nil) -> Int {
        let total = books.reduce(0) { sum, book in sum + readWords(book, documentsURL: documentsURL) }
        let formatted = format(total)
        UserDefaults.standard.set("\(formatted.value) \(formatted.unit)",
                                  forKey: "wordcount.totalText")
        return total
    }

    static func format(_ words: Int) -> (value: String, unit: String) {
        if words >= 10000 {
            return (String(format: "%.1f", Double(words) / 10000), "万字")
        }
        return ("\(words)", "字")
    }

    private static func readWords(_ book: Book, documentsURL: URL? = nil) -> Int {
        guard book.lastReadAt != nil, !book.spine.isEmpty else { return 0 }
        let chapters = chapterWords(book, documentsURL: documentsURL)
        guard !chapters.isEmpty else { return 0 }
        if book.isAtEnd { return chapters.reduce(0, +) }
        let index = min(max(book.spineIndex, 0), chapters.count - 1)
        let finished = chapters[..<index].reduce(0, +)
        let ratio = book.pageCount > 0 ? Double(book.page) / Double(book.pageCount) : 0
        return finished + Int(Double(chapters[index]) * min(1, ratio))
    }

    private static func cacheURL(_ documentsURL: URL?) -> URL {
        (documentsURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("wordcounts.json")
    }

    private static func chapterWords(_ book: Book, documentsURL: URL? = nil) -> [Int] {
        let documents = documentsURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let extracted = documents.appendingPathComponent("Books/\(book.id.uuidString)/extracted")
        // 指纹：各章文件大小+修改时间，编辑后自动失效
        var fingerprint = ""
        for path in book.spine {
            let url = extracted.appendingPathComponent(path)
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            fingerprint += "\(values?.fileSize ?? 0)-\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0));"
        }
        var cache: [String: Entry] = [:]
        if let data = try? Data(contentsOf: cacheURL(documentsURL)),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            cache = decoded
        }
        if let entry = cache[book.id.uuidString], entry.fingerprint == fingerprint {
            return entry.chapters
        }
        let chapters = book.spine.map { path -> Int in
            let url = extracted.appendingPathComponent(path)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
            return countWords(stripNonBody(text))
        }
        cache[book.id.uuidString] = Entry(fingerprint: fingerprint, chapters: chapters)
        if let data = try? JSONEncoder().encode(cache) {
            try? data.write(to: cacheURL(documentsURL), options: .atomic)
        }
        return chapters
    }

    /// 去掉 head/style/script，只数正文
    private static func stripNonBody(_ html: String) -> String {
        var text = html
        for tag in ["head", "style", "script"] {
            while let start = text.range(of: "<\(tag)", options: .caseInsensitive),
                  let end = text.range(of: "</\(tag)>", options: .caseInsensitive,
                                       range: start.lowerBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        return text
    }

    /// 中文按字、英文/数字按词、标点空白不计
    private static func countWords(_ html: String) -> Int {
        var count = 0
        var inTag = false
        var inWord = false
        for character in html {
            if character == "<" { inTag = true; inWord = false; continue }
            if character == ">" { inTag = false; continue }
            if inTag { continue }
            if character.isWhitespace || character.isPunctuation {
                inWord = false
            } else if character.isASCII {
                if !inWord { count += 1; inWord = true }
            } else {
                count += 1
                inWord = false
            }
        }
        return count
    }
}
