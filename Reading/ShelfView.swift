import SwiftUI
import LocalAuthentication

struct ShelfView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var showImporter = false
    @State private var bookToDelete: Book?
    @State private var bookToEdit: Book?
    @State private var bookToCover: Book?
    @State private var bookToReplace: Book?
    @State private var exportItem: ExportItem?
    @State private var shelfMessage: String?
    @State private var readingBook: Book?
    @State private var statusFilter: ReadingStatus?
    @State private var showPrivate = false
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var confirmBatchDelete = false
    @State private var exportItems: [URL] = []
    @State private var exporting = false
    @AppStorage("shelf.listMode") private var listMode = false

    private var visibleBooks: [Book] {
        let pool = store.books.filter { showPrivate ? $0.isPrivate : !$0.isPrivate }
        let filtered = statusFilter.map { f in pool.filter { $0.status == f } } ?? pool
        if statusFilter == .reading {
            return filtered.sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
        }
        return filtered
    }

    private func export(_ book: Book) {
        let extracted = store.extractedDirectory(book)
        let title = book.title
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try BookEditor.exportEPUB(extracted: extracted, title: title)
                }.value
                exportItem = ExportItem(url: url)
            } catch {
                shelfMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func exportSelected() {
        let jobs = store.books.filter { selected.contains($0.id) }
            .map { (store.extractedDirectory($0), $0.title) }
        exporting = true
        Task {
            let urls = await withTaskGroup(of: URL?.self) { group in
                for (extracted, title) in jobs {
                    group.addTask(priority: .userInitiated) {
                        try? BookEditor.exportEPUB(extracted: extracted, title: title)
                    }
                }
                var result: [URL] = []
                for await url in group { if let url { result.append(url) } }
                return result
            }
            exporting = false
            if urls.isEmpty { shelfMessage = "导出失败" } else { exportItems = urls }
        }
    }

    private func count(_ status: ReadingStatus?) -> Int {
        status.map { f in store.books.filter { $0.status == f }.count } ?? store.books.count
    }

    private var emptyFilterText: String {
        switch statusFilter {
        case .want?: return "没有想读的书\n新导入的书会出现在这里"
        case .reading?: return "没有在读的书\n打开一本书就会变为在读"
        case .finished?: return "还没有读完的书\n读到最后一页会自动归到这里"
        case nil: return showPrivate ? "私密书架还是空的\n长按书籍可加入" : "这里还没有书"
        }
    }

    private let columns = [GridItem(.flexible(), spacing: 16),
                           GridItem(.flexible(), spacing: 16),
                           GridItem(.flexible(), spacing: 16)]

    private func bookButton(_ book: Book) -> some View {
        Button {
            if selecting {
                if selected.contains(book.id) { selected.remove(book.id) }
                else { selected.insert(book.id) }
            } else { readingBook = book }
        } label: {
            Group {
                if listMode { BookRow(book: book) } else { BookCell(book: book) }
            }
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected.contains(book.id) ? .blue : .secondary)
                        .background(Circle().fill(.white))
                        .padding(6)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { bookMenu(book) }
    }

    private var chipRow: some View {
        HStack(spacing: 8) {
            filterChip("全部", active: statusFilter == nil) { statusFilter = nil }
            ForEach(ReadingStatus.allCases, id: \.self) { status in
                filterChip(status.rawValue, active: statusFilter == status) { statusFilter = status }
            }
            Menu {
                Button {
                    selecting.toggle()
                    if !selecting { selected = [] }
                } label: { Label(selecting ? "取消选择" : "选择", systemImage: "checkmark.circle") }
                Button { listMode.toggle() } label: {
                    Label(listMode ? "网格显示" : "列表显示",
                          systemImage: listMode ? "square.grid.2x2" : "list.bullet")
                }
                Button { showImporter = true } label: { Label("导入书籍", systemImage: "plus.circle") }
                Button {
                    if showPrivate { showPrivate = false } else { unlockPrivate() }
                } label: {
                    Label(showPrivate ? "返回书架" : "私密书架", systemImage: showPrivate ? "books.vertical" : "lock")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.bold))
                    .frame(width: 34, height: 34)
                    .background(selecting ? Color.blue : Color(.secondarySystemBackground), in: Circle())
                    .foregroundStyle(selecting ? .white : .primary)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(spacing: 0) {
            if !store.books.isEmpty {
                chipRow
            }
            Group {
                if store.books.isEmpty {
                    emptyState
                } else if visibleBooks.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "books.vertical")
                            .font(.system(size: 40)).foregroundStyle(.secondary)
                        Text(emptyFilterText)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LazyVGrid(columns: listMode ? [GridItem(.flexible())] : columns, spacing: 20) {
                        ForEach(visibleBooks) { book in
                            bookButton(book)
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
            }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    HStack {
                        Button("全选") { selected = Set(visibleBooks.map(\.id)) }
                        Spacer()
                        Text("已选 \(selected.count) 本").foregroundStyle(.secondary)
                        Spacer()
                        Button(exporting ? "导出中…" : "导出") { exportSelected() }.disabled(selected.isEmpty || exporting)
                        Button("删除", role: .destructive) { confirmBatchDelete = true }
                            .disabled(selected.isEmpty)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .glassEffect()
                    .padding(.horizontal, 16).padding(.bottom, 8)
                }
            }
            .alert("删除选中的 \(selected.count) 本书？", isPresented: $confirmBatchDelete) {
                Button("删除", role: .destructive) {
                    for book in store.books where selected.contains(book.id) { store.delete(book) }
                    selected = []; selecting = false
                }
                Button("取消", role: .cancel) {}
            } message: { Text("将从书架移除，删除后无法恢复") }
            .sheet(isPresented: Binding(get: { !exportItems.isEmpty },
                                         set: { if !$0 { exportItems = [] } })) {
                ShareSheet(items: exportItems)
            }
            .navigationTitle("书架")
            .toolbarTitleDisplayMode(.inlineLarge)
            .sheet(item: $bookToEdit) { book in
                EditBookView(book: book)
            }
            .sheet(item: $bookToCover) { book in
                CoverEditorView(book: book)
            }
            .sheet(item: $bookToReplace) { book in
                FindReplaceView(book: book, extracted: store.extractedDirectory(book))
            }
            .sheet(item: $exportItem) { item in
                ShareSheet(items: [item.url])
            }
            .alert("书架", isPresented: Binding(get: { shelfMessage != nil },
                                               set: { if !$0 { shelfMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(shelfMessage ?? "") }
            .fullScreenCover(item: $readingBook, onDismiss: { store.flushProgress() }) { book in
                LibraryReader(store: store, book: book)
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
            .alert("删除这本书？", isPresented: Binding(
                get: { bookToDelete != nil },
                set: { if !$0 { bookToDelete = nil } }
            )) {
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


    private func unlockPrivate() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            shelfMessage = "设备未设置密码，无法打开私密书架"
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: "打开私密书架") { success, _ in
            DispatchQueue.main.async { if success { showPrivate = true } }
        }
    }

    @ViewBuilder
    private func bookMenu(_ book: Book) -> some View {
                                    Menu {
                                        ForEach(ReadingStatus.allCases, id: \.self) { status in
                                            statusItem(status.rawValue, checked: book.status == status) {
                                                store.setStatus(bookID: book.id, status: status)
                                            }
                                        }
                                        Divider()
                                        statusItem("自动判定", checked: book.manualStatus == nil) {
                                            store.setStatus(bookID: book.id, status: nil)
                                        }
                                    } label: {
                                        Label("标记状态（当前：\(book.status.rawValue)）", systemImage: "bookmark")
                                    }
                                    Button {
                                        bookToCover = book
                                    } label: {
                                        Label("更换封面", systemImage: "photo")
                                    }
                                    Button {
                                        bookToReplace = book
                                    } label: {
                                        Label("查找替换", systemImage: "magnifyingglass")
                                    }
                                    Button {
                                        bookToEdit = book
                                    } label: {
                                        Label("编辑书名/作者", systemImage: "pencil")
                                    }
                                    if BookEditor.hasBackups(extracted: store.extractedDirectory(book)) {
                                        Button {
                                            let n = BookEditor.restore(extracted: store.extractedDirectory(book))
                                            shelfMessage = "已还原 \(n) 个文件的原始内容"
                                        } label: {
                                            Label("还原编辑", systemImage: "arrow.uturn.backward")
                                        }
                                    }
                                    Button {
                                        store.setPrivate(bookID: book.id, isPrivate: !book.isPrivate)
                                    } label: {
                                        Label(book.isPrivate ? "移出私密书架" : "加入私密书架",
                                              systemImage: book.isPrivate ? "lock.open" : "lock")
                                    }
                                    Button(role: .destructive) {
                                        bookToDelete = book
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    }

    private func filterChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(active ? .semibold : .regular))
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(active ? Color.accentColor : Color(.secondarySystemBackground), in: Capsule())
                .foregroundStyle(active ? Color.white : .primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func statusItem(_ title: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if checked { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            Image(systemName: "books.vertical")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("书架还是空的")
                .font(.title3.weight(.semibold))
            Text("导入 EPUB、TXT 开始阅读")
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

private struct ExportItem: Identifiable {
    let id = UUID()
    let url: URL
}
