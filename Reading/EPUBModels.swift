import Foundation

nonisolated struct EPUBSpineItem: Sendable {
    let path: String          // 相对解压根目录
    let properties: String    // itemref 的 properties，如 duokan-page-fullscreen
}

nonisolated struct EPUBTOCEntry: Sendable, Identifiable {
    let id: Int
    let title: String
    let path: String
    let fragment: String?
    let depth: Int
}

nonisolated struct EPUBBook: Sendable {
    let key: String           // 进度存储键
    let rootURL: URL          // 解压目录
    let title: String
    let author: String
    let coverURL: URL?
    let spine: [EPUBSpineItem]
    let toc: [EPUBTOCEntry]

    func spineIndex(of path: String) -> Int? {
        spine.firstIndex { $0.path == path }
    }
}

nonisolated enum EPUBError: LocalizedError {
    case badZip(String)
    case missing(String)
    case emptySpine

    var errorDescription: String? {
        switch self {
        case .badZip(let s): return "EPUB 压缩包损坏或不支持：\(s)"
        case .missing(let s): return "EPUB 缺少文件：\(s)"
        case .emptySpine: return "EPUB 没有可阅读的章节"
        }
    }
}
