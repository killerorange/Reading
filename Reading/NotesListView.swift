import SwiftUI

/// 集成方提供的书籍信息。进度 0...1。
struct NotesBookInfo {
    var title: String
    var cover: UIImage? = nil
    var progress: Double? = nil
    /// 不传则用本阅读器统计的累计时长
    var readingSeconds: Int? = nil
    /// 想读 / 在读 / 已读（Models.swift）
    var status: ReadingStatus? = nil
}

/// 笔记列表组件，嵌入「笔记」标签页。自身不带 NavigationStack。
struct NotesListView: View {
    /// 可选：返回集成方的书名、封面、进度
    var bookInfo: (String) -> NotesBookInfo? = { _ in nil }
    /// 点某条笔记：用 bookKey 找到文件，打开 ReaderView(url:progressKey:jump:)
    let onOpen: (NoteLocation) -> Void

    private enum Filter: String, CaseIterable {
        case all = "全部", books = "按书", highlight = "高亮", underline = "划线", thought = "想法"
    }

    private struct Row: Identifiable {
        let bookKey: String
        let item: Annotation
        var id: UUID { item.id }
    }

    private struct ExportFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    @ObservedObject private var store = AnnotationStore.shared
    @ObservedObject private var stats = ReadingStats.shared
    @State private var filter = Filter.all
    @State private var byBookOrder = false
    @State private var query = ""
    @State private var selectedBook: String?
    @State private var editing: Row?
    @State private var exportFile: ExportFile?

    init(bookInfo: @escaping (String) -> NotesBookInfo? = { _ in nil },
         onOpen: @escaping (NoteLocation) -> Void) {
        self.bookInfo = bookInfo
        self.onOpen = onOpen
    }

    private var showingBooks: Bool { filter == .books && selectedBook == nil }

    var body: some View {
        VStack(spacing: 8) {
            Picker("筛选", selection: $filter) {
                ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: filter) { _, _ in selectedBook = nil }

            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索原文和想法", text: $query)
                }
                .padding(8)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                Menu {
                    Picker("排序", selection: $byBookOrder) {
                        Text("按时间（新→旧）").tag(false)
                        Text("按书中顺序").tag(true)
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down").frame(width: 32, height: 32)
                }
                Menu {
                    Button("导出全部笔记") { export(nil) }
                    if let selectedBook {
                        Button("导出本书笔记") { export(selectedBook) }
                    } else {
                        ForEach(bookKeys, id: \.self) { key in
                            Button("导出《\(title(key))》") { export(key) }
                        }
                    }
                } label: {
                    Image(systemName: "square.and.arrow.up").frame(width: 32, height: 32)
                }
                .disabled(store.books.isEmpty)
            }

            if let selectedBook {
                HStack {
                    Button { self.selectedBook = nil } label: { Label("全部书籍", systemImage: "chevron.left") }
                    Spacer()
                    Text(title(selectedBook)).font(.headline).lineLimit(1)
                }
            }

            if showingBooks { bookList } else { noteList }
        }
        .padding(.horizontal)
        .background {
            if showingBooks { Color(uiColor: .systemGroupedBackground).ignoresSafeArea() }
        }
        .sheet(item: $editing) { row in
            NoteEditorView(quote: row.item.displayQuote, initial: row.item.thought) { text in
                store.update(row.item.id, bookKey: row.bookKey, thought: text)
            }
        }
        .sheet(item: $exportFile) { file in
            ShareSheet(items: [file.url])
        }
    }

    // MARK: - 数据

    private var bookKeys: [String] {
        store.books.keys.sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
    }

    private func title(_ key: String) -> String {
        bookInfo(key)?.title ?? store.books[key]?.title ?? "未知书籍"
    }

    private var rows: [Row] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        var result: [Row] = []
        for (key, book) in store.books {
            if filter == .books, key != selectedBook { continue }
            for item in book.items {
                switch filter {
                case .highlight where item.style == .underline: continue
                case .underline where item.style != .underline: continue
                case .thought where item.thought.isEmpty: continue
                default: break
                }
                if !needle.isEmpty, !item.displayQuote.localizedCaseInsensitiveContains(needle),
                   !item.thought.localizedCaseInsensitiveContains(needle) { continue }
                result.append(Row(bookKey: key, item: item))
            }
        }
        if byBookOrder {
            return result.sorted {
                ($0.bookKey, $0.item.spineIndex, $0.item.anchor.textStart)
                    < ($1.bookKey, $1.item.spineIndex, $1.item.anchor.textStart)
            }
        }
        return result.sorted { $0.item.createdAt > $1.item.createdAt }
    }

    private func export(_ key: String?) {
        if let url = try? store.exportMarkdownFile(bookKey: key) { exportFile = ExportFile(url: url) }
    }

    // MARK: - 视图

    private var bookList: some View {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let keys = bookKeys.filter { key in
            needle.isEmpty || store.items(for: key).contains {
                $0.displayQuote.localizedCaseInsensitiveContains(needle) || $0.thought.localizedCaseInsensitiveContains(needle)
            }
        }
        let total = store.books.values.reduce(0) { $0 + $1.items.count }
        return ScrollView {
            LazyVStack(spacing: 12) {
                if !keys.isEmpty {
                    Text("共 \(total) 个笔记 · 留在了 \(store.books.count) 本书上")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                ForEach(keys, id: \.self) { key in
                    Button { selectedBook = key } label: { bookCard(key) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 8)
        }
        .overlay { if keys.isEmpty { empty } }
    }

    private func bookCard(_ key: String) -> some View {
        let info = bookInfo(key)
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(store.items(for: key).count)").font(.system(size: 34, weight: .semibold))
                    Text("个笔记").font(.subheadline)
                }
                Text("《\(title(key))》").font(.headline).lineLimit(2)
                Text(subtitle(key, info)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Group {
                if let cover = info?.cover ?? store.cover(for: key) {
                    Image(uiImage: cover).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color(uiColor: .tertiarySystemFill)
                        Image(systemName: "book.closed").foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 72, height: 98)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }

    private func subtitle(_ key: String, _ info: NotesBookInfo?) -> String {
        let minutes = (info?.readingSeconds ?? stats.seconds(for: key)) / 60
        let time = minutes < 60 ? "阅读 \(minutes) 分钟" : "阅读 \(minutes / 60) 小时 \(minutes % 60) 分钟"
        let status = info?.status ?? info?.progress.map { $0 >= 0.999 ? .finished : .reading }
        switch status {
        case .want?:
            return "想读"
        case .reading?:
            let percent = info?.progress.map { "进度 \(Int(min(1, max(0, $0)) * 100))%" }
            return ["在读", percent, time].compactMap { $0 }.joined(separator: " · ")
        case .finished?:
            return "已读完 · " + time
        case nil:
            return time
        }
    }

    /// 匹配到的关键词标红
    private func marked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return result }
        var from = result.startIndex
        while from < result.endIndex,
              let range = result[from...].range(of: needle, options: [.caseInsensitive]) {
            result[range].foregroundColor = Color.red
            from = range.upperBound
        }
        return result
    }

    /// 引文只显示几行，匹配处靠后时从它前面一点开始
    private func excerpt(_ text: String) -> String {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty, let range = text.range(of: needle, options: [.caseInsensitive]),
              text.distance(from: text.startIndex, to: range.lowerBound) > 50 else { return text }
        return "…" + String(text[text.index(range.lowerBound, offsetBy: -20)...])
    }

    private var noteList: some View {
        let shown = rows
        return List(shown) { row in
            Button {
                onOpen(NoteLocation(bookKey: row.bookKey, spineIndex: row.item.spineIndex,
                                    chapterPath: row.item.chapterPath, anchor: row.item.anchor,
                                    annotationID: row.item.id))
            } label: {
                cell(row)
            }
            .swipeActions {
                Button("删除", role: .destructive) { store.delete(row.item.id, bookKey: row.bookKey) }
                Button("想法") { editing = row }
            }
            .contextMenu {
                Button("编辑想法", systemImage: "pencil") { editing = row }
                Button("删除", systemImage: "trash", role: .destructive) {
                    store.delete(row.item.id, bookKey: row.bookKey)
                }
            }
        }
        .listStyle(.plain)
        .overlay { if shown.isEmpty { empty } }
    }

    private var empty: some View {
        Text(query.isEmpty ? "还没有内容\n阅读时长按文字即可高亮或记笔记" : "没有匹配的结果")
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
    }

    private func cell(_ row: Row) -> some View {
        let item = row.item
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(Color(uiColor: item.style.uiColor)).frame(width: 4)
                Text(marked(excerpt(item.displayQuote)))
                    .underline(item.style == .underline, color: Color(uiColor: item.style.uiColor))
                    .lineLimit(4)
            }
            .fixedSize(horizontal: false, vertical: true)
            if !item.thought.isEmpty {
                Label { Text(marked(excerpt(item.thought))) } icon: { Image(systemName: "bubble.left") }.font(.subheadline)
            }
            Text("\(item.style.name) · 《\(title(row.bookKey))》\(item.chapterTitle) · \(item.createdAt.formatted(date: .numeric, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
    }
}

/// 引文 + 想法输入
struct NoteEditorView: View {
    let quote: String
    var title = "笔记"
    let onSave: (String) -> Void
    var onTyping: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(quote: String, initial: String, title: String = "笔记", onTyping: @escaping () -> Void = {}, onSave: @escaping (String) -> Void) {
        self.quote = quote
        self.title = title
        self.onSave = onSave
        self.onTyping = onTyping
        _text = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    Text(quote).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100)
                Divider()
                TextEditor(text: $text)
                    .focused($focused)
                    .onChange(of: text) { _, _ in onTyping() }
            }
            .padding()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                }
            }
            .onAppear { focused = true }
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
