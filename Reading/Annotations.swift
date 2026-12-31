import SwiftUI
import Combine
import CryptoKit

nonisolated enum MarkStyle: String, Codable, CaseIterable, Sendable {
    case yellow, green, blue, pink, orange, underline

    var name: String {
        switch self {
        case .yellow: return "黄色高亮"
        case .green: return "绿色高亮"
        case .blue: return "蓝色高亮"
        case .pink: return "粉色高亮"
        case .orange: return "橙色高亮"
        case .underline: return "下划线"
        }
    }

    var uiColor: UIColor {
        switch self {
        case .yellow: return UIColor(red: 1, green: 0.82, blue: 0.08, alpha: 1)
        case .green: return UIColor(red: 0.30, green: 0.80, blue: 0.35, alpha: 1)
        case .blue: return UIColor(red: 0.25, green: 0.62, blue: 1, alpha: 1)
        case .pink: return UIColor(red: 1, green: 0.40, blue: 0.62, alpha: 1)
        case .orange: return UIColor(red: 1, green: 0.56, blue: 0.10, alpha: 1)
        case .underline: return UIColor(red: 0.92, green: 0.30, blue: 0.24, alpha: 1)
        }
    }
}

/// 锚点：节点路径 + 偏移；失败时按摘录和前后文搜索。
nonisolated struct TextAnchor: Codable, Hashable, Sendable {
    var startPath: [Int]
    var startOffset: Int
    var endPath: [Int]
    var endOffset: Int
    var quote: String
    var prefix: String
    var suffix: String
    var textStart: Int

    var js: [String: Any] {
        ["startPath": startPath, "startOffset": startOffset, "endPath": endPath, "endOffset": endOffset,
         "quote": quote, "prefix": prefix, "suffix": suffix, "textStart": textStart]
    }

    init?(js: [String: Any]) {
        func int(_ key: String) -> Int? { (js[key] as? NSNumber)?.intValue }
        func path(_ key: String) -> [Int]? { (js[key] as? [NSNumber])?.map(\.intValue) }
        guard let sp = path("startPath"), let so = int("startOffset"),
              let ep = path("endPath"), let eo = int("endOffset"),
              let quote = js["quote"] as? String, let start = int("textStart") else { return nil }
        startPath = sp
        startOffset = so
        endPath = ep
        endOffset = eo
        self.quote = quote
        prefix = js["prefix"] as? String ?? ""
        suffix = js["suffix"] as? String ?? ""
        textStart = start
    }
}

nonisolated struct Annotation: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var style: MarkStyle
    var thought: String = ""
    var chapterPath: String
    var chapterTitle: String
    var spineIndex: Int
    var anchor: TextAnchor
    var createdAt = Date()
    var updatedAt = Date()

    /// 显示用引文（去掉换行和段首空白）
    var displayQuote: String { Annotation.clean(anchor.quote) }

    static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

nonisolated struct BookAnnotations: Codable, Sendable {
    var version = 1
    var bookKey: String
    var title: String
    var author: String
    var items: [Annotation]
}

/// 点笔记跳回原文时交给集成方的信息。
nonisolated struct NoteLocation: Hashable, Sendable {
    let bookKey: String
    let spineIndex: Int
    let chapterPath: String
    let anchor: TextAnchor
    let annotationID: UUID
}

/// 按书分文件存储：Application Support/Annotations/<hash>.json
@MainActor
final class AnnotationStore: ObservableObject {
    static let shared = AnnotationStore()

    @Published private(set) var books: [String: BookAnnotations] = [:]
    private let folder: URL
    private var covers: [String: UIImage] = [:]

    /// 测试注入临时目录；生产走 shared 默认路径
    init(folderURL: URL? = nil) {
        folder = folderURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Annotations", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let book = try? JSONDecoder().decode(BookAnnotations.self, from: data) {
                books[book.bookKey] = book
            }
        }
    }

    private func url(_ bookKey: String, _ ext: String) -> URL {
        let hash = SHA256.hash(data: Data(bookKey.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(hash + "." + ext)
    }

    func items(for bookKey: String) -> [Annotation] { books[bookKey]?.items ?? [] }

    func add(_ item: Annotation, replacing: Set<UUID> = [], bookKey: String, title: String, author: String) {
        var book = books[bookKey] ?? BookAnnotations(bookKey: bookKey, title: title, author: author, items: [])
        book.title = title
        book.author = author
        book.items.removeAll { replacing.contains($0.id) }
        book.items.append(item)
        save(book)
    }

    func update(_ id: UUID, bookKey: String, style: MarkStyle? = nil, thought: String? = nil) {
        guard var book = books[bookKey], let i = book.items.firstIndex(where: { $0.id == id }) else { return }
        if let style { book.items[i].style = style }
        if let thought { book.items[i].thought = thought }
        book.items[i].updatedAt = Date()
        save(book)
    }

    func delete(_ id: UUID, bookKey: String) {
        guard var book = books[bookKey] else { return }
        book.items.removeAll { $0.id == id }
        if book.items.isEmpty { removeBook(bookKey) } else { save(book) }
    }

    /// 备份恢复：按笔记 ID 去重合并，返回新增条数
    func merge(_ incoming: BookAnnotations) -> Int {
        var book = books[incoming.bookKey]
            ?? BookAnnotations(bookKey: incoming.bookKey, title: incoming.title, author: incoming.author, items: [])
        let existing = Set(book.items.map(\.id))
        let added = incoming.items.filter { !existing.contains($0.id) }
        book.items.append(contentsOf: added)
        if !added.isEmpty || books[incoming.bookKey] == nil { save(book) }
        return added.count
    }

    /// 书架删书时调用
    func removeBook(_ bookKey: String) {
        books[bookKey] = nil
        try? FileManager.default.removeItem(at: url(bookKey, "json"))
        try? FileManager.default.removeItem(at: url(bookKey, "cover"))
        covers[bookKey] = nil
    }

    private func save(_ book: BookAnnotations) {
        books[book.bookKey] = book
        do {
            try JSONEncoder().encode(book).write(to: url(book.bookKey, "json"), options: .atomic)
        } catch {
            print("保存笔记失败:", error)
        }
    }

    // MARK: - 封面（缓存目录可能被系统清掉，这里另存缩略图）

    func saveCover(_ source: URL?, bookKey: String) {
        let target = url(bookKey, "cover")
        guard !FileManager.default.fileExists(atPath: target.path), let source,
              let image = UIImage(contentsOfFile: source.path),
              let thumb = image.preparingThumbnail(of: CGSize(width: 120, height: 160)),
              let data = thumb.jpegData(compressionQuality: 0.8) else { return }
        try? data.write(to: target)
    }

    func cover(for bookKey: String) -> UIImage? {
        if let image = covers[bookKey] { return image }
        let image = UIImage(contentsOfFile: url(bookKey, "cover").path)
        covers[bookKey] = image
        return image
    }

    // MARK: - 导出

    /// bookKey 为 nil 表示全部
    func markdown(bookKey: String? = nil) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let selected = books.values
            .filter { bookKey == nil || $0.bookKey == bookKey }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        var out = "# 读书笔记\n"
        for book in selected {
            out += "\n## 《\(book.title)》\(book.author.isEmpty ? "" : " — " + book.author)\n"
            var chapter: String?
            let ordered = book.items.sorted {
                ($0.spineIndex, $0.anchor.textStart) < ($1.spineIndex, $1.anchor.textStart)
            }
            for item in ordered {
                if item.chapterTitle != chapter {
                    chapter = item.chapterTitle
                    out += "\n### \(item.chapterTitle)\n"
                }
                let quoted: [String] = item.displayQuote.split(separator: "\n").map { "> \($0)" }
                out += "\n"
                out += quoted.joined(separator: "\n>\n")
                out += "\n\n"
                if !item.thought.isEmpty { out += "想法：\(item.thought)\n\n" }
                out += "*\(item.style.name) · \(formatter.string(from: item.createdAt))*\n"
            }
        }
        return out
    }

    func exportMarkdownFile(bookKey: String? = nil) throws -> URL {
        let raw = bookKey.flatMap { books[$0]?.title } ?? "全部笔记"
        let name = String(raw.map { "/\\:".contains($0) ? "_" : $0 }.prefix(60))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).md")
        try Data(markdown(bookKey: bookKey).utf8).write(to: file, options: .atomic)
        return file
    }

    /// 完整数据备份
    func exportJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(books.values.sorted { $0.bookKey < $1.bookKey })
    }
}
