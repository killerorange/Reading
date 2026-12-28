import SwiftUI

/// 笔记标签页：嵌入 NotesListView，点条目跳回原文。
struct NotesTabView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var jumpRequest: JumpRequest?

    private struct JumpRequest: Identifiable {
        let book: Book
        let location: NoteLocation
        var id: String { book.id.uuidString + location.chapterPath }
    }

    var body: some View {
        NavigationStack {
            NotesListView(bookInfo: { key in
                guard let book = store.books.first(where: { $0.id.uuidString == key }) else { return nil }
                let cover = store.coverURL(book).flatMap { CoverCache.image(at: $0) }
                let progress: Double? = switch book.status {
                case .want: nil
                case .reading: book.progressFraction
                case .finished: 1
                }
                return NotesBookInfo(title: book.title, cover: cover, progress: progress,
                                     status: book.status)
            }) { location in
                if let book = store.books.first(where: { $0.id.uuidString == location.bookKey }) {
                    jumpRequest = JumpRequest(book: book, location: location)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top) {
                PageHeader(title: "笔记")
            }
            .fullScreenCover(item: $jumpRequest, onDismiss: { store.flushProgress() }) { request in
                LibraryReader(store: store, book: request.book, jump: request.location)
            }
        }
    }
}
