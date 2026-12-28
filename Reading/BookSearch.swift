import Foundation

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
