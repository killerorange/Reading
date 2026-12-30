import SwiftUI

/// 本地书架搜索：按书名/作者过滤，点结果打开书
struct ShelfSearchView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var query = ""
    @State private var readingBook: Book?

    private var results: [Book] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.books }
        return store.books.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.author.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if results.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 40)).foregroundStyle(.secondary)
                        Text(query.isEmpty ? "书架还是空的" : "没有找到「\(query)」")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { book in
                                Button { readingBook = book } label: { row(book) }
                                    .buttonStyle(.plain)
                                Divider().padding(.leading, 76)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
            .navigationTitle("搜索书架")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "书名或作者")
            .fullScreenCover(item: $readingBook, onDismiss: { store.flushProgress() }) { book in
                LibraryReader(store: store, book: book)
            }
        }
    }

    private func row(_ book: Book) -> some View {
        HStack(spacing: 12) {
            Group {
                if let url = store.coverURL(book), let image = CoverCache.image(at: url) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(red: 0.13, green: 0.28, blue: 0.55))
                        Text(book.title).font(.caption2).foregroundStyle(.white)
                            .lineLimit(3).padding(4)
                    }
                }
            }
            .frame(width: 48, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.subheadline.weight(.medium)).lineLimit(2)
                if !book.author.isEmpty {
                    Text(book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text("\(book.status.rawValue) · \(book.progressText)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}
