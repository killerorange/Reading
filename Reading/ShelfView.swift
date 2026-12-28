import SwiftUI

struct ShelfView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var showImporter = false
    @State private var bookToDelete: Book?
    @State private var bookToEdit: Book?
    @State private var bookToReplace: Book?
    @State private var exportItem: ExportItem?
    @State private var shelfMessage: String?
    @State private var readingBook: Book?
    @State private var statusFilter: ReadingStatus?
    @State private var groupFilter: UUID?
    @AppStorage("shelf.displayMode") private var displayMode = "grid"
    @State private var selecting = false
    @State private var selected: Set<UUID> = []
    @State private var showNewGroup = false
    @State private var newGroupName = ""
    @State private var groupToRename: BookGroup?
    @State private var renameText = ""

    private var visibleBooks: [Book] {
        var filtered = statusFilter.map { f in store.books.filter { $0.status == f } } ?? store.books
        if let groupFilter { filtered = filtered.filter { $0.groupID == groupFilter } }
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

    private func count(_ status: ReadingStatus?) -> Int {
        status.map { f in store.books.filter { $0.status == f }.count } ?? store.books.count
    }

    private var emptyFilterText: String {
        switch statusFilter {
        case .want?: return "没有想读的书\n新导入的书会出现在这里"
        case .reading?: return "没有在读的书\n打开一本书就会变为在读"
        case .finished?: return "还没有读完的书\n读到最后一页会自动归到这里"
        case nil: return "这里还没有书"
        }
    }

    private let columns = [GridItem(.flexible(), spacing: 16),
                           GridItem(.flexible(), spacing: 16),
                           GridItem(.flexible(), spacing: 16)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
            PageHeader(title: selecting ? "已选 \(selected.count) 本" : "书架",
                       onAdd: selecting ? nil : { showImporter = true },
                       menu: AnyView(shelfMenu))
            if !store.books.isEmpty {
                Picker("状态筛选", selection: $statusFilter) {
                    Text("全部 \(count(nil))").tag(ReadingStatus?.none)
                    ForEach(ReadingStatus.allCases, id: \.self) { status in
                        Text("\(status.rawValue) \(count(status))").tag(ReadingStatus?.some(status))
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                if !store.groups.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            chip("全部分组", active: groupFilter == nil) { groupFilter = nil }
                            ForEach(store.groups) { group in
                                chip("\(group.name) \(store.books.filter { $0.groupID == group.id }.count)",
                                     active: groupFilter == group.id) {
                                    groupFilter = groupFilter == group.id ? nil : group.id
                                }
                                .contextMenu {
                                    Button { groupToRename = group; renameText = group.name } label: {
                                        Label("改名", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        if groupFilter == group.id { groupFilter = nil }
                                        store.dissolveGroup(id: group.id)
                                    } label: {
                                        Label("解散分组", systemImage: "folder.badge.minus")
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.bottom, 8)
                }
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
                    ScrollView {
                        if displayMode == "list" {
                            LazyVStack(spacing: 0) {
                                ForEach(visibleBooks) { book in
                                    Button { tap(book) } label: { listRow(book) }
                                        .buttonStyle(.plain)
                                        .contextMenu { bookMenu(book) }
                                    Divider().padding(.leading, 76)
                                }
                            }
                            .padding(.horizontal, 16)
                        } else {
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(visibleBooks) { book in
                                Button { tap(book) } label: {
                                    BookCell(book: book)
                                        .overlay(alignment: .topTrailing) { selectionBadge(book) }
                                }
                                .buttonStyle(.plain)
                                .contextMenu { bookMenu(book) }
                            }
                        }
                        .padding(16)
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if selecting { selectionBar }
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $bookToEdit) { book in
                EditBookView(book: book)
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
            .alert("创建分组", isPresented: $showNewGroup) {
                TextField("分组名称", text: $newGroupName)
                Button("创建") {
                    store.createGroup(name: newGroupName, bookIDs: selected)
                    newGroupName = ""; endSelecting()
                }
                Button("取消", role: .cancel) { newGroupName = "" }
            }
            .alert("分组改名", isPresented: Binding(get: { groupToRename != nil },
                                                  set: { if !$0 { groupToRename = nil } })) {
                TextField("分组名称", text: $renameText)
                Button("保存") {
                    if let groupToRename { store.renameGroup(id: groupToRename.id, name: renameText) }
                    groupToRename = nil
                }
                Button("取消", role: .cancel) { groupToRename = nil }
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
                                        bookToEdit = book
                                    } label: {
                                        Label("编辑书名/作者", systemImage: "pencil")
                                    }
                                    Button {
                                        bookToReplace = book
                                    } label: {
                                        Label("查找替换（删广告/改错字）", systemImage: "magnifyingglass")
                                    }
                                    Button {
                                        export(book)
                                    } label: {
                                        Label("导出 EPUB", systemImage: "square.and.arrow.up")
                                    }
                                    if BookEditor.hasBackups(extracted: store.extractedDirectory(book)) {
                                        Button {
                                            let n = BookEditor.restore(extracted: store.extractedDirectory(book))
                                            shelfMessage = "已还原 \(n) 个文件的原始内容"
                                        } label: {
                                            Label("还原编辑", systemImage: "arrow.uturn.backward")
                                        }
                                    }
                                    Button(role: .destructive) {
                                        bookToDelete = book
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                    }

    private func tap(_ book: Book) {
        if selecting {
            if selected.contains(book.id) { selected.remove(book.id) } else { selected.insert(book.id) }
        } else {
            readingBook = book
        }
    }

    @ViewBuilder
    private func selectionBadge(_ book: Book) -> some View {
        if selecting {
            Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 22))
                .foregroundStyle(selected.contains(book.id) ? Color.accentColor : .secondary)
                .background(Circle().fill(Color.white.opacity(0.9)))
                .padding(4)
        }
    }

    private func listRow(_ book: Book) -> some View {
        HStack(spacing: 12) {
            if selecting { selectionBadge(book) }
            Group {
                if let url = store.coverURL(book), let image = CoverCache.image(at: url) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.13, green: 0.28, blue: 0.55))
                        Text(book.title).font(.caption2).foregroundStyle(.white).lineLimit(3).padding(4)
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

    private func chip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(active ? Color.accentColor.opacity(0.15) : Color(.secondarySystemBackground),
                            in: Capsule())
                .foregroundStyle(active ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
    }

    private var shelfMenu: some View {
        Menu {
            if selecting {
                Button(role: .cancel) { selecting = false; selected = [] } label: {
                    Label("取消选择", systemImage: "xmark")
                }
            } else {
                Button { selecting = true } label: { Label("选择", systemImage: "checkmark.circle") }
                Divider()
                Button { displayMode = "list" } label: {
                    if displayMode == "list" { Label("列表", systemImage: "checkmark") }
                    else { Label("列表", systemImage: "list.bullet") }
                }
                Button { displayMode = "grid" } label: {
                    if displayMode == "grid" { Label("网格", systemImage: "checkmark") }
                    else { Label("网格", systemImage: "square.grid.2x2") }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.headline)
                .frame(width: 36, height: 36)
        }
        .glassEffect(.regular.interactive(), in: .circle)
    }

    private var selectionBar: some View {
        HStack(spacing: 20) {
            Button("创建分组") { showNewGroup = true }
                .disabled(selected.isEmpty)
            Menu("移入分组") {
                ForEach(store.groups) { group in
                    Button(group.name) { store.assign(bookIDs: selected, to: group.id); endSelecting() }
                }
                if store.groups.isEmpty { Text("还没有分组") }
            }
            .disabled(selected.isEmpty)
            Button("移出分组") { store.assign(bookIDs: selected, to: nil); endSelecting() }
                .disabled(selected.isEmpty)
            Spacer()
            Button("完成") { endSelecting() }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .padding(.horizontal, 16).padding(.bottom, 8)
    }

    private func endSelecting() { selecting = false; selected = [] }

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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

private struct ExportItem: Identifiable {
    let id = UUID()
    let url: URL
}
