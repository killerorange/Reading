import Foundation

/// 阅读字数估算：全书正文字数 × 阅读进度，结果缓存
enum WordCount {
    static func totalWords(for books: [Book]) -> Int {
        books.reduce(0) { sum, book in
            sum + Int(Double(bookWords(book)) * book.progressFraction)
        }
    }

    static func format(_ words: Int) -> (value: String, unit: String) {
        if words >= 10000 {
            return (String(format: "%.1f", Double(words) / 10000), "万字")
        }
        return ("\(words)", "字")
    }

    private static func bookWords(_ book: Book) -> Int {
        let key = "wordcount.\(book.id.uuidString)"
        if let cached = UserDefaults.standard.object(forKey: key) as? Int, cached > 0 {
            return cached
        }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let extracted = documents.appendingPathComponent("Books/\(book.id.uuidString)/extracted")
        var total = 0
        if let enumerator = FileManager.default.enumerator(at: extracted, includingPropertiesForKeys: nil) {
            for case let file as URL in enumerator {
                let ext = file.pathExtension.lowercased()
                guard ["xhtml", "html", "htm"].contains(ext),
                      let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                total += stripTags(text).count
            }
        }
        if total > 0 { UserDefaults.standard.set(total, forKey: key) }
        return total
    }

    private static func stripTags(_ html: String) -> String {
        var result = ""
        var inTag = false
        for character in html {
            if character == "<" { inTag = true }
            else if character == ">" { inTag = false }
            else if !inTag, !character.isWhitespace { result.append(character) }
        }
        return result
    }
}
