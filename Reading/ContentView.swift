import SwiftUI
import UniformTypeIdentifiers
import UIKit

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
        .preferredColorScheme(.light)
    }
}

private struct ShelfView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var showImporter = false
    @State private var bookToDelete: Book?
    @State private var readingBook: Book?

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
                                Button {
                                    readingBook = book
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
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("书架").font(.title2.weight(.bold))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showImporter = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .fullScreenCover(item: $readingBook) { book in
                ReaderView(book: book)
            }
            .sheet(isPresented: $showImporter) {
                DocumentPicker { urls in
                    for url in urls {
                        store.importEPUB(from: url)
                    }
                    showImporter = false
                } onCancel: {
                    showImporter = false
                }
                .ignoresSafeArea()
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
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text(title).font(.title2.weight(.bold))
                }
            }
        }
    }
}

private struct SettingsView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("阅读") {
                    LabeledContent("深色模式", value: "阅读页内切换")
                    LabeledContent("整体缩放", value: "阅读页主题面板")
                }
                Section("关于") {
                    LabeledContent("版本", value: "0.3.0（Claude 阅读页集成）")
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("设置").font(.title2.weight(.bold))
                }
            }
        }
    }
}


/// UIKit 文档选择器：绕开 SwiftUI fileImporter 在 iOS 26 上的回调问题。
struct DocumentPicker: UIViewControllerRepresentable {
    var onPick: ([URL]) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.epub], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void

        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
