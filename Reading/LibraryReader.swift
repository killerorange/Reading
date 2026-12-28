import SwiftUI

/// 书架和笔记页打开书的唯一入口：进度回写在这里接好。
/// 关闭时请在 fullScreenCover 的 onDismiss 里调 store.flushProgress。
struct LibraryReader: View {
    let store: LibraryStore
    let book: Book
    var jump: NoteLocation? = nil

    var body: some View {
        ReaderView(url: store.extractedDirectory(book),
                   progressKey: book.id.uuidString,
                   jump: jump, displayTitle: book.title) { spine, _, page, count in
            store.updateProgress(bookID: book.id, spineIndex: spine, page: page, pageCount: count)
        }
    }
}
