import Foundation
import Combine

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var books: [Book] = []
    @Published var importError: String?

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

    /// 导入 EPUB：复制进沙盒、解压、解析元数据。返回新书，失败返回 nil 并设置 importError。
    @discardableResult
    func importEPUB(from sourceURL: URL) -> Book? {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer { if scoped { sourceURL.stopAccessingSecurityScopedResource() } }
        do {
            let id = UUID()
            let folder = "Books/\(id.uuidString)"
            let directory = documentsURL.appendingPathComponent(folder)
            let extracted = directory.appendingPathComponent("extracted")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let epubCopy = directory.appendingPathComponent("book.epub")
            try fm.copyItem(at: sourceURL, to: epubCopy)
            let zip = try ZipArchive(url: epubCopy)
            try zip.extractAll(to: extracted)
            let info = try EPUBParser.parse(extractedRoot: extracted)
            let book = Book(id: id, title: info.title, author: info.author,
                            folder: folder, coverPath: info.coverPath,
                            spine: info.spine, toc: info.toc, addedAt: Date())
            books.insert(book, at: 0)
            save()
            return book
        } catch {
            importError = "导入失败：\(error.localizedDescription)"
            return nil
        }
    }

    func delete(_ book: Book) {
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
        save()
    }

    func book(withID id: UUID) -> Book? {
        books.first { $0.id == id }
    }
}
