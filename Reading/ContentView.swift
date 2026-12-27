import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        TabView {
            Tab("书架", systemImage: "books.vertical") {
                ShelfView()
            }
            Tab("笔记", systemImage: "highlighter") {
                PlaceholderView(title: "笔记", systemImage: "highlighter",
                                message: "高亮和想法会出现在这里")
            }
            Tab("阅读时间", systemImage: "clock") {
                PlaceholderView(title: "阅读时间", systemImage: "clock",
                                message: "今日与累计阅读时长会出现在这里")
            }
            Tab("设置", systemImage: "gearshape") {
                SettingsView()
            }
        }
    }
}

private struct ShelfView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var showImporter = false
    @State private var bookToDelete: Book?

    private let columns = [GridItem(.flexible(), spacing: 16),
                           GridItem(.flexible(), spacing: 16),
                           GridItem(.flexible(), spacing: 16)]

    var body: some View {
        NavigationStack {
            Group {
                if store.books.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(store.books) { book in
                                NavigationLink {
                                    ReaderView(book: book)
                                } label: {
                                    BookCell(book: book)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        bookToDelete = book
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .overlay {
                if store.isImporting {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在导入…")
                            .font(.subheadline)
                    }
                    .padding(24)
                    .glassEffect(.regular, in: .rect(cornerRadius: 20))
                }
            }
            .navigationTitle("书架")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [UTType(importedAs: "org.idpf.epub-container")],
                          allowsMultipleSelection: true) { result in
                if case .success(let urls) = result {
                    for url in urls {
                        store.importEPUB(from: url)
                    }
                }
            }
            .alert("导入失败", isPresented: Binding(
                get: { store.importError != nil },
                set: { if !$0 { store.importError = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(store.importError ?? "")
            }
            .confirmationDialog("删除这本书？", isPresented: Binding(
                get: { bookToDelete != nil },
                set: { if !$0 { bookToDelete = nil } }
            ), titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let bookToDelete { store.delete(bookToDelete) }
                    bookToDelete = nil
                }
                Button("取消", role: .cancel) { bookToDelete = nil }
            } message: {
                Text(bookToDelete.map { "《\($0.title)》将从书架移除" } ?? "")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "books.vertical")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("书架还是空的")
                .font(.title3.weight(.semibold))
            Text("导入精排 EPUB 开始阅读")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button("导入书籍") {
                showImporter = true
            }
            .font(.headline)
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .padding(32)
    }
}

private struct BookCell: View {
    @EnvironmentObject private var store: LibraryStore
    let book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover
                .aspectRatio(0.72, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
            Text(book.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 4) {
                if !book.author.isEmpty {
                    Text(book.author)
                        .lineLimit(1)
                }
                Spacer()
                Text(book.progressText)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var cover: some View {
        if let url = store.coverURL(book),
           let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(red: 0.13, green: 0.28, blue: 0.55))
                Text(book.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(10)
            }
        }
    }
}

private struct PlaceholderView: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: systemImage)
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(32)
            .navigationTitle(title)
        }
    }
}

private struct SettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("阅读") {
                    LabeledContent("深色模式", value: "里程碑 2")
                    LabeledContent("整体缩放", value: "里程碑 2")
                }
                Section("关于") {
                    LabeledContent("版本", value: "0.2.0（里程碑 1 阅读核心）")
                }
            }
            .navigationTitle("设置")
        }
    }
}
