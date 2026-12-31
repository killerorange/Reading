import Foundation
import Combine
import UIKit

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var books: [Book] = []
    @Published var importError: String?
    @Published private(set) var isImporting = false

    private let fm = FileManager.default

    /// 阅读中的进度先记在这里，不发布、不落盘；退出阅读页或 App 转后台时写一次。
    /// 翻页位置本身由 BookStore 每页即时保存，这里只影响书架显示。
    private var pendingProgress: PendingProgress?
    private var resignWatch: AnyCancellable?

    private struct PendingProgress {
        let bookID: UUID
        var spineIndex: Int
        var page: Int
        var pageCount: Int
        var lastReadAt: Date
        var finishedAt: Date?   // 期间到过末页就记下，往回翻也不丢
    }

    /// 测试注入临时目录；生产为沙盒 Documents
    let documentsOverride: URL?
    let stats: ReadingStats
    var documentsURL: URL {
        documentsOverride ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var indexURL: URL {
        documentsURL.appendingPathComponent("books.json")
    }

    init(documentsURL: URL? = nil, stats: ReadingStats = .shared) {
        documentsOverride = documentsURL
        self.stats = stats
        load()
        resignWatch = NotificationCenter.default
            .publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.flushProgress() }
    }

    func bookDirectory(_ book: Book) -> URL {
        documentsURL.appendingPathComponent(book.folder)
    }

    func extractedDirectory(_ book: Book) -> URL {
        bookDirectory(book).appendingPathComponent("extracted")
    }

    func setCover(bookID: UUID, imageData: Data) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        let name = "custom-cover-\(UUID().uuidString).jpg"
        let url = extractedDirectory(books[index]).appendingPathComponent(name)
        var data = imageData
        if let image = UIImage(data: imageData), let cg = image.cgImage {
            let target: CGFloat = 0.72
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let cropW = min(w, h * target), cropH = cropW / target
            let rect = CGRect(x: (w - cropW) / 2, y: (h - cropH) / 2, width: cropW, height: cropH)
            if let cropped = cg.cropping(to: rect) {
                data = UIImage(cgImage: cropped).jpegData(compressionQuality: 0.85) ?? imageData
            }
        }
        try? data.write(to: url, options: .atomic)
        books[index].coverPath = name
        save()
    }

    func coverURL(_ book: Book) -> URL? {
        guard let coverPath = book.coverPath else { return nil }
        return extractedDirectory(book).appendingPathComponent(coverPath)
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([Book].self, from: data) else { return }
        books = decoded.sorted { ($0.lastReadAt ?? $0.addedAt) > ($1.lastReadAt ?? $1.addedAt) }
    }

    private func save() {
        PrivateBooks.sync(from: books)
        guard let data = try? JSONEncoder().encode(books) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    /// 导入 EPUB：后台解压解析，避免大书卡住界面。
    func importEPUB(from sourceURL: URL) {
        // 必须在选择器回调内立刻复制到沙盒：系统给的临时副本在回调返回后可能被回收
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        let ext = sourceURL.pathExtension.lowercased()
        let tempCopy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        do {
            try fm.copyItem(at: sourceURL, to: tempCopy)
        } catch {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
            importError = "读取文件失败：\(error.localizedDescription)"
            return
        }
        if scoped { sourceURL.stopAccessingSecurityScopedResource() }
        isImporting = true
        let documents = documentsURL
        Task.detached(priority: .userInitiated) {
            defer { try? FileManager.default.removeItem(at: tempCopy) }
            let result: Result<Book, Error>
            do {
                result = .success(try ext == "txt" ? Self.doImportTXT(from: tempCopy, documentsURL: documents, title: sourceURL.deletingPathExtension().lastPathComponent) : Self.doImport(from: tempCopy, documentsURL: documents))
            } catch {
                result = .failure(error)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isImporting = false
                switch result {
                case .success(let book):
                    self.books.insert(book, at: 0)
                    self.save()
                case .failure(let error):
                    self.importError = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private nonisolated static func doImport(from sourceURL: URL, documentsURL: URL) throws -> Book {
        let fm = FileManager.default
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
        let id = UUID()
        let folder = "Books/\(id.uuidString)"
        let directory = documentsURL.appendingPathComponent(folder)
        let extracted = directory.appendingPathComponent("extracted")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let epubCopy = directory.appendingPathComponent("book.epub")
        try fm.copyItem(at: sourceURL, to: epubCopy)
        try ZipArchive.extract(epubCopy, to: extracted)
        let info: EPUBBook
        do {
            info = try EPUBParser.parse(root: extracted, key: id.uuidString)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
        try? fm.removeItem(at: epubCopy)   // 只留解压版，省一份原件
        let coverPath = info.coverURL.map { url -> String in
            let rootPath = extracted.standardizedFileURL.path + "/"
            let path = url.standardizedFileURL.path
            return path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)) : url.lastPathComponent
        }
        let toc = info.toc.map { entry in
            TOCItem(title: entry.title,
                    href: entry.path + (entry.fragment.map { "#\($0)" } ?? ""),
                    level: entry.depth)
        }
        return Book(id: id, title: info.title, author: info.author,
                    folder: folder, coverPath: coverPath,
                    spine: info.spine.map(\.path), toc: toc, addedAt: Date())
    }

    nonisolated static func doImportTXT(from sourceURL: URL, documentsURL: URL, title: String) throws -> Book {
        let fm = FileManager.default
        let raw = try Data(contentsOf: sourceURL)
        let text = String(data: raw, encoding: .utf8)
            ?? String(data: raw, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
            ?? String(decoding: raw, as: UTF8.self)
        let id = UUID()
        let folder = "Books/\(id.uuidString)"
        let extracted = documentsURL.appendingPathComponent(folder).appendingPathComponent("extracted")
        try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
        let pattern = "^\\s*(第[0-9一二三四五六七八九十百千零两]+[章节回卷部篇].{0,40})$"
        let regex = try NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
        let ns = text as NSString
        var chapters: [(String, String)] = []
        var lastTitle = "开始"
        var lastStart = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let body = ns.substring(with: NSRange(location: lastStart, length: match.range.location - lastStart))
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chapters.append((lastTitle, body))
            }
            lastTitle = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            lastStart = match.range.location + match.range.length
        }
        chapters.append((lastTitle, ns.substring(from: lastStart)))
        var spine: [String] = []
        var toc: [TOCItem] = []
        for (index, chapter) in chapters.enumerated() {
            let name = "chapter-\(index).xhtml"
            let paragraphs = chapter.1.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .map { "<p>" + $0.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;") + "</p>" }
                .joined()
            let html = "<html><head><meta charset=\"utf-8\"/><title>\(chapter.0)</title></head><body><h2>\(chapter.0)</h2>\(paragraphs)</body></html>"
            try html.write(to: extracted.appendingPathComponent(name), atomically: true, encoding: .utf8)
            spine.append(name)
            toc.append(TOCItem(title: chapter.0, href: name, level: 0))
        }
        let meta = extracted.appendingPathComponent("META-INF")
        try fm.createDirectory(at: meta, withIntermediateDirectories: true)
        try "<?xml version=\"1.0\"?><container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>"
            .write(to: meta.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)
        let esc = { (t: String) in t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
        let navLinks = toc.map { "<li><a href=\"\($0.href)\">\(esc($0.title))</a></li>" }.joined()
        let nav = "<html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><meta charset=\"utf-8\"/><title>目录</title></head><body><nav epub:type=\"toc\"><ol>\(navLinks)</ol></nav></body></html>"
        try nav.write(to: extracted.appendingPathComponent("nav.xhtml"), atomically: true, encoding: .utf8)
        let items = spine.enumerated().map { "<item id=\"c\($0.offset)\" href=\"\($0.element)\" media-type=\"application/xhtml+xml\"/>" }.joined()
            + "<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>"
        let refs = spine.indices.map { "<itemref idref=\"c\($0)\"/>" }.joined()
        let opf = "<?xml version=\"1.0\" encoding=\"utf-8\"?><package xmlns=\"http://www.idpf.org/2007/opf\" unique-identifier=\"uid\" version=\"3.0\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:identifier id=\"uid\">\(id.uuidString)</dc:identifier><dc:title>\(title)</dc:title><dc:language>zh</dc:language></metadata><manifest>\(items)</manifest><spine>\(refs)</spine></package>"
        try opf.write(to: extracted.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)
        return Book(id: id, title: title, author: "", folder: folder, coverPath: nil,
                    spine: spine, toc: toc, addedAt: Date())
    }

    func delete(_ book: Book) {
        AnnotationStore.shared.removeBook(book.id.uuidString)
        try? fm.removeItem(at: bookDirectory(book))
        books.removeAll { $0.id == book.id }
        save()
    }

    func updateProgress(bookID: UUID, spineIndex: Int, page: Int, pageCount: Int) {
        guard var probe = book(withID: bookID) else { return }
        if pendingProgress?.bookID != bookID { flushProgress() }
        var pending = PendingProgress(bookID: bookID, spineIndex: spineIndex, page: page,
                                      pageCount: max(1, pageCount), lastReadAt: Date(),
                                      finishedAt: pendingProgress?.finishedAt)
        probe.spineIndex = pending.spineIndex
        probe.page = pending.page
        probe.pageCount = pending.pageCount
        probe.lastReadAt = pending.lastReadAt
        if probe.isAtEnd, pending.finishedAt == nil { pending.finishedAt = Date() }
        pendingProgress = pending
    }

    /// 把暂存的进度写进书架并落盘。没有暂存时什么也不做。
    func flushProgress() {
        guard let pending = pendingProgress else { return }
        pendingProgress = nil
        guard let index = books.firstIndex(where: { $0.id == pending.bookID }) else { return }
        var book = books[index]
        book.spineIndex = pending.spineIndex
        book.page = pending.page
        book.pageCount = pending.pageCount
        book.lastReadAt = pending.lastReadAt
        if book.finishedAt == nil { book.finishedAt = pending.finishedAt }
        books[index] = book     // 整本一次赋值，只发布一次
        save()
    }

    /// 书架长按编辑：只改显示用的书名/作者，不动书籍文件与进度。
    func updateMetadata(bookID: UUID, title: String, author: String) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        books[index].title = trimmedTitle
        books[index].author = author.trimmingCharacters(in: .whitespacesAndNewlines)
        save()
    }

    /// 长按手动标记想读/在读/已读；传 nil 恢复自动判定。
    func setPrivate(bookID: UUID, isPrivate: Bool) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].isPrivate = isPrivate
        if isPrivate { stats.deleteBookRecord(bookID.uuidString) }
        save()
    }

    func setStatus(bookID: UUID, status: ReadingStatus?) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].manualStatus = status
        save()
    }

    /// 备份恢复：把进度/状态写回已匹配的书
    func applyBackupMeta(_ meta: JuduBackup.BookMeta, to bookID: UUID) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].spineIndex = min(meta.spineIndex, max(books[index].spine.count - 1, 0))
        books[index].page = meta.page
        books[index].pageCount = meta.pageCount
        books[index].lastReadAt = meta.lastReadAt
        books[index].manualStatus = meta.manualStatus
        books[index].finishedAt = meta.finishedAt
        save()
    }

    /// 自动测试种子：直接塞一本书进书架（仅 UI 测试启动参数触发）
    func seedForUITest(_ book: Book) {
        books = [book]
        save()
    }

    func book(withID id: UUID) -> Book? {
        books.first { $0.id == id }
    }
}
