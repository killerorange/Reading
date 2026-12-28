import Foundation
import Combine

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var books: [Book] = []
    @Published var importError: String?
    @Published private(set) var isImporting = false

    private let fm = FileManager.default

    var documentsURL: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    private var indexURL: URL {
        documentsURL.appendingPathComponent("books.json")
    }

    init() {
        load()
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
        guard let index = books.firstIndex(where: { $0.id == bookID }) else { return }
        books[index].spineIndex = spineIndex
        books[index].page = page
        books[index].pageCount = max(1, pageCount)
        books[index].lastReadAt = Date()
        if books[index].finishedAt == nil, books[index].isAtEnd {
            books[index].finishedAt = Date()
        }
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

    func book(withID id: UUID) -> Book? {
        books.first { $0.id == id }
    }
}
