import Foundation
import Combine
import UIKit

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var books: [Book] = []
    @Published private(set) var groups: [BookGroup] = BookGroupStore.load()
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

    var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var indexURL: URL {
        documentsURL.appendingPathComponent("books.json")
    }

    init() {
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
        guard let data = try? JSONEncoder().encode(books) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    /// 导入 EPUB：后台解压解析，避免大书卡住界面。
    func importEPUB(from sourceURL: URL) {
        // 必须在选择器回调内立刻复制到沙盒：系统给的临时副本在回调返回后可能被回收
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        let tempCopy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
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
                result = .success(try Self.doImport(from: tempCopy, documentsURL: documents))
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
        let info = try EPUBParser.parse(root: extracted, key: id.uuidString)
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
    func setStatus(bookID: UUID, status: ReadingStatus?) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].manualStatus = status
        save()
    }

    // MARK: - 分组

    func createGroup(name: String, bookIDs: Set<UUID>) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let group = BookGroup(name: trimmed)
        groups.append(group)
        BookGroupStore.save(groups)
        assign(bookIDs: bookIDs, to: group.id)
    }

    func assign(bookIDs: Set<UUID>, to groupID: UUID?) {
        for index in books.indices where bookIDs.contains(books[index].id) {
            books[index].groupID = groupID
        }
        save()
    }

    func renameGroup(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].name = trimmed
        BookGroupStore.save(groups)
    }

    /// 解散分组不删书
    func dissolveGroup(id: UUID) {
        groups.removeAll { $0.id == id }
        BookGroupStore.save(groups)
        assign(bookIDs: Set(books.filter { $0.groupID == id }.map(\.id)), to: nil)
    }

    func replaceGroups(_ newGroups: [BookGroup]) {
        groups = newGroups
        BookGroupStore.save(groups)
    }

    /// 备份恢复：把进度/状态/分组写回已匹配的书
    func applyBackupMeta(_ meta: JuduBackup.BookMeta, to bookID: UUID) {
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].spineIndex = min(meta.spineIndex, max(books[index].spine.count - 1, 0))
        books[index].page = meta.page
        books[index].pageCount = meta.pageCount
        books[index].lastReadAt = meta.lastReadAt
        books[index].manualStatus = meta.manualStatus
        books[index].finishedAt = meta.finishedAt
        books[index].groupID = meta.groupID
        save()
    }

    func book(withID id: UUID) -> Book? {
        books.first { $0.id == id }
    }
}
