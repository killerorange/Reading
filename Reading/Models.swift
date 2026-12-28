import Foundation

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

    var progressFraction: Double {
        guard !spine.isEmpty else { return 0 }
        let chapterFraction = Double(spineIndex) / Double(spine.count)
        let pageFraction = pageCount > 0 ? Double(page) / Double(pageCount) / Double(spine.count) : 0
        return min(1, chapterFraction + pageFraction)
    }

    var progressText: String {
        guard !spine.isEmpty else { return "" }
        let chapterFraction = Double(spineIndex) / Double(spine.count)
        let pageFraction = pageCount > 0 ? Double(page) / Double(pageCount) / Double(spine.count) : 0
        let percent = min(100, Int(((chapterFraction + pageFraction) * 100).rounded()))
        return "\(percent)%"
    }
}

struct TOCItem: Codable, Hashable, Identifiable {
    var id: String { href + title }
    var title: String
    /// 相对解压目录的路径，可带 #fragment
    var href: String
    var level: Int
}
