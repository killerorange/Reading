import Foundation

enum ReadingStatus: String, Codable, CaseIterable {
    case want = "想读"
    case reading = "在读"
    case finished = "已读"
}

struct Book: Codable, Identifiable, Hashable {
    var id: UUID
    var title: String
    var author: String
    /// 相对 Documents 的目录名，如 Books/<uuid>
    var folder: String
    /// 封面图片相对书籍目录的路径，可空
    var coverPath: String?
    /// 阅读顺序：相对解压目录的章节文件路径
    var spine: [String]
    var toc: [TOCItem]
    var addedAt: Date
    // 进度
    var spineIndex: Int = 0
    var page: Int = 0
    var pageCount: Int = 1
    var lastReadAt: Date?
    /// 手动标记的状态；nil 表示按进度自动判定，手动标记后不再被自动规则覆盖
    var manualStatus: ReadingStatus?
    /// 第一次读到末页的时间；之后往回翻仍算已读
    var finishedAt: Date?
    /// 私密书架：不出现在书架、不记录统计
    var isPrivate: Bool = false

    /// 停在最后一章的最后一页。要求打开过：新书的默认值在单章书上也像是“末页”
    var isAtEnd: Bool {
        lastReadAt != nil && !spine.isEmpty && spineIndex >= spine.count - 1 && page >= pageCount - 1
    }

    var status: ReadingStatus {
        if let manualStatus { return manualStatus }
        if finishedAt != nil || isAtEnd { return .finished }
        if lastReadAt != nil || spineIndex > 0 || page > 0 { return .reading }
        return .want
    }

    var progressFraction: Double {
        guard !spine.isEmpty else { return 0 }
        if isAtEnd { return 1 }
        let chapterFraction = Double(spineIndex) / Double(spine.count)
        let pageFraction = pageCount > 0 ? Double(page) / Double(pageCount) / Double(spine.count) : 0
        return min(1, chapterFraction + pageFraction)
    }

    var progressText: String {
        guard !spine.isEmpty else { return "" }
        // 向下取整：没到末页不显示 100%
        return "\(Int(progressFraction * 100))%"
    }
}

struct TOCItem: Codable, Hashable, Identifiable {
    var id: String { href + title }
    var title: String
    /// 相对解压目录的路径，可带 #fragment
    var href: String
    var level: Int
}

/// 私密书籍键集合（供计时层判断，不记录统计）
enum PrivateBooks {
    private static let key = "private.bookKeys"
    static func contains(_ bookKey: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(bookKey)
    }
    static func sync(from books: [Book]) {
        UserDefaults.standard.set(books.filter(\.isPrivate).map { $0.id.uuidString }, forKey: key)
    }
}
