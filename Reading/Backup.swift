import Foundation

/// 备份文件（不含书籍本体）：笔记、统计、进度/状态、排版与外观设置
struct JuduBackup: Codable {
    var formatVersion = 1
    var exportedAt = Date()
    var books: [BookMeta] = []
    var annotations: [BookAnnotations] = []
    var stats = ReadingStats.Storage()
    var typography: [String: TypographySettings] = [:]
    var appearance: String?
    var zoom: Double?

    struct BookMeta: Codable {
        var id: UUID
        var title: String
        var author: String
        var spineIndex: Int
        var page: Int
        var pageCount: Int
        var lastReadAt: Date?
        var manualStatus: ReadingStatus?
        var finishedAt: Date?
    }
}

@MainActor
enum BackupService {
    static func makeBackup(store: LibraryStore, stats: ReadingStats = .shared,
                           annotations: AnnotationStore = .shared) -> JuduBackup {
        var backup = JuduBackup()
        backup.books = store.books.map {
            JuduBackup.BookMeta(id: $0.id, title: $0.title, author: $0.author,
                                spineIndex: $0.spineIndex, page: $0.page, pageCount: $0.pageCount,
                                lastReadAt: $0.lastReadAt, manualStatus: $0.manualStatus,
                                finishedAt: $0.finishedAt)
        }
            backup.annotations = Array(annotations.books.values)
        stats.save()
        backup.stats = stats.data
        backup.typography = TypographyStore.all()
        backup.appearance = UserDefaults.standard.string(forKey: AppAppearance.key)
        backup.zoom = UserDefaults.standard.object(forKey: "epub.zoom") as? Double
        return backup
    }

    static func exportFile(store: LibraryStore) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(makeBackup(store: store))
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("judu-backup-\(formatter.string(from: Date())).json")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// 恢复：按书籍 ID 优先、其次书名+作者匹配已导入的书；
    /// 未匹配到的笔记/统计保留原键待关联，不丢弃。返回说明文字。
    static func restore(from url: URL, store: LibraryStore, stats: ReadingStats = .shared,
                        annotations: AnnotationStore = .shared) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(JuduBackup.self, from: data)
        guard backup.formatVersion == 1 else {
            throw NSError(domain: "JuduBackup", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "不支持的备份版本"])
        }

        // 旧键 -> 新键 映射
        var keyMap: [String: String] = [:]
        var matched = 0
        for meta in backup.books {
            let target = store.books.first { $0.id == meta.id && $0.title == meta.title }
                ?? store.books.first { $0.title == meta.title && $0.author == meta.author }
            if let target {
                keyMap[meta.id.uuidString] = target.id.uuidString
                matched += 1
                store.applyBackupMeta(meta, to: target.id)
            }
        }

        // 笔记：按 ID 去重合并，未匹配保留原键
        var noteCount = 0
        for var book in backup.annotations {
            if let newKey = keyMap[book.bookKey] { book.bookKey = newKey }
            noteCount += annotations.merge(book)
        }

        // 统计：逐日逐书取较大值，避免重复恢复翻倍
        var incoming = backup.stats
        var remappedDays: [String: [String: Double]] = [:]
        for (day, perBook) in incoming.days {
            for (key, seconds) in perBook {
                let newKey = keyMap[key] ?? key
                remappedDays[day, default: [:]][newKey] = max(remappedDays[day]?[newKey] ?? 0, seconds)
            }
        }
        incoming.days = remappedDays
        var remappedTitles: [String: String] = [:]
        for (key, title) in incoming.titles { remappedTitles[keyMap[key] ?? key] = title }
        incoming.titles = remappedTitles
        stats.merge(incoming)

        // 排版：映射键后覆盖
        var typography = TypographyStore.all()
        for (key, value) in backup.typography {
            typography[keyMap[key] ?? key] = value
        }
        TypographyStore.replaceAll(typography)

        if let appearance = backup.appearance {
            UserDefaults.standard.set(appearance, forKey: AppAppearance.key)
        }
        if let zoom = backup.zoom {
            UserDefaults.standard.set(zoom, forKey: "epub.zoom")
        }

        let unmatched = backup.books.count - matched
        return "已恢复：匹配 \(matched) 本书、笔记 \(noteCount) 条"
            + (unmatched > 0 ? "；\(unmatched) 本书尚未导入，其笔记与统计已保留，导入后重新恢复一次即可对上" : "")
    }
}
