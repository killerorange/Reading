import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct ContentView: View {
    @AppStorage("app.appearance") private var appearance = "system"
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        TabView {
            Tab("书架", systemImage: "books.vertical") {
                ShelfView()
            }
            Tab("笔记", systemImage: "highlighter") {
                NotesTabView()
            }
            Tab("阅读统计", systemImage: "chart.bar") {
                StatsView()
            }
            Tab("设置", systemImage: "gearshape") {
                SettingsView()
            }
        }
    }
}

/// 自定义顶栏：iOS 26 工具栏会把标题文字压成省略号，标题改自己排一行。
private struct PageHeader: View {
    let title: String
    var onAdd: (() -> Void)? = nil

    var body: some View {
        HStack {
            Text(title)
                .font(.title2.weight(.bold))
            Spacer()
            if let onAdd {
                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .font(.headline)
                        .frame(width: 36, height: 36)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("导入书籍")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

private struct ShelfView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var showImporter = false
    @State private var bookToDelete: Book?
    @State private var bookToEdit: Book?
    @State private var bookToReplace: Book?
    @State private var exportItem: ExportItem?
    @State private var shelfMessage: String?
    @State private var readingBook: Book?
    @State private var statusFilter: ReadingStatus?

    private var visibleBooks: [Book] {
        let filtered = statusFilter.map { f in store.books.filter { $0.status == f } } ?? store.books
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
            PageHeader(title: "书架") { showImporter = true }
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
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(visibleBooks) { book in
                                Button {
                                    readingBook = book
                                } label: {
                                    BookCell(book: book)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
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
            .fullScreenCover(item: $readingBook) { book in
                ReaderView(url: store.extractedDirectory(book),
                           progressKey: book.id.uuidString) { spine, _, page, count in
                    store.updateProgress(bookID: book.id, spineIndex: spine, page: page, pageCount: count)
                }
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

private struct BookCell: View {
    @EnvironmentObject private var store: LibraryStore
    let book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover
                .aspectRatio(0.72, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    Text(book.status.rawValue)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(statusColor)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background {
                            // 浅底小字：白底上叠一层淡色，任何封面上都看得清
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white.opacity(0.9))
                                .overlay(RoundedRectangle(cornerRadius: 4).fill(statusColor.opacity(0.12)))
                        }
                        .padding(4)
                }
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

    private var statusColor: Color {
        switch book.status {
        case .want: return .gray
        case .reading: return .blue
        case .finished: return .green
        }
    }

    @ViewBuilder
    private var cover: some View {
        if let url = store.coverURL(book),
           let image = CoverCache.image(at: url) {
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

/// 每翻一页书架都会刷新，封面缓存起来避免反复读盘
@MainActor
private enum CoverCache {
    static let cache = NSCache<NSURL, UIImage>()

    static func image(at url: URL) -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top) {
                PageHeader(title: title)
            }
        }
    }
}

/// 笔记标签页：嵌入 Claude 的 NotesListView，点条目跳回原文。
private struct NotesTabView: View {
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
            .fullScreenCover(item: $jumpRequest) { request in
                ReaderView(url: store.extractedDirectory(request.book),
                           progressKey: request.book.id.uuidString,
                           jump: request.location) { spine, _, page, count in
                    store.updateProgress(bookID: request.book.id, spineIndex: spine,
                                         page: page, pageCount: count)
                }
            }
        }
    }
}

/// 阅读统计：日/周/月/年/全部分区，数据来自 ReadingStats。
private struct StatsView: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var stats = ReadingStats.shared
    @State private var range: StatsRange = .week
    private let ranges: [(StatsRange, String)] = [(.day, "日"), (.week, "周"), (.month, "月"),
                                                   (.year, "年"), (.all, "全部")]

    private var interval: DateInterval { stats.interval(range) }
    private var total: Int { stats.total(in: interval) }
    private var ranking: [BookReading] {
        // 书名以书架现名为准，改名后统计同步
        stats.ranking(in: interval).map { item in
            guard let book = store.books.first(where: { $0.id.uuidString == item.bookKey }) else { return item }
            return BookReading(bookKey: item.bookKey, title: book.title, seconds: item.seconds)
        }
    }

    /// 柱状图数据：日/周/月按天，年按月，全部按年。
    private var bars: [(label: String, seconds: Int)] {
        let daily = stats.daily(in: interval)
        switch range {
        case .day, .week, .month:
            let f = DateFormatter(); f.dateFormat = range == .month ? "d" : "E"
            return daily.map { (f.string(from: $0.date), $0.seconds) }
        case .year:
            let f = DateFormatter(); f.dateFormat = "M月"
            var sums: [Int: Int] = [:]
            for d in daily { sums[Calendar.current.component(.month, from: d.date), default: 0] += d.seconds }
            return (1...12).map { ("\($0)月", sums[$0] ?? 0) }
        case .all:
            var sums: [Int: Int] = [:]
            for d in daily { sums[Calendar.current.component(.year, from: d.date), default: 0] += d.seconds }
            return sums.keys.sorted().map { ("\($0)", sums[$0] ?? 0) }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Picker("统计范围", selection: $range) {
                        ForEach(ranges, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .pickerStyle(.segmented)

                    HStack(spacing: 12) {
                        statCard(title: "本期时长", value: format(total))
                        statCard(title: "阅读天数", value: "\(stats.readingDayCount) 天")
                        statCard(title: "连续阅读", value: "\(stats.currentStreak) 天")
                    }

                    if bars.contains(where: { $0.seconds > 0 }) {
                        barChart
                    } else {
                        Text("这个区间还没有阅读记录")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .padding(.vertical, 24)
                    }

                    if !ranking.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("单书排行").font(.headline)
                            ForEach(ranking) { item in
                                HStack {
                                    Text(item.title).lineLimit(1)
                                    Spacer()
                                    Text(format(item.seconds)).foregroundStyle(.secondary)
                                }
                                .font(.subheadline)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Text("累计阅读 \(format(stats.totalSeconds)) · 最长连续 \(stats.longestStreak) 天")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top) {
                PageHeader(title: "阅读统计")
            }
        }
    }

    private func statCard(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.headline)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var barChart: some View {
        let maxSeconds = max(1, bars.map(\.seconds).max() ?? 1)
        return HStack(alignment: .bottom, spacing: bars.count > 14 ? 2 : 6) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(bar.seconds > 0 ? Color.accentColor : Color(.systemGray5))
                        .frame(height: max(3, 110 * CGFloat(bar.seconds) / CGFloat(maxSeconds)))
                    if bars.count <= 14 {
                        Text(bar.label).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 140, alignment: .bottom)
    }

    private func format(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) 秒" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分"
    }
}

/// 书架长按编辑书名/作者。
private struct EditBookView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @State private var title: String
    @State private var author: String

    init(book: Book) {
        self.book = book
        _title = State(initialValue: book.title)
        _author = State(initialValue: book.author)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("书名") {
                    TextField("书名", text: $title)
                }
                Section("作者") {
                    TextField("作者（可空）", text: $author)
                }
            }
            .navigationTitle("编辑书籍")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.updateMetadata(bookID: book.id, title: title, author: author)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct SettingsView: View {
    @AppStorage("app.appearance") private var appearance = "system"
    var body: some View {
        NavigationStack {
            List {
                Section("阅读") {
                    Picker("外观", selection: $appearance) {
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                        Text("跟随系统").tag("system")
                    }
                    LabeledContent("整体缩放", value: "阅读页主题面板")
                }
                Section("关于") {
                    LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top) {
                PageHeader(title: "设置")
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


private struct ExportItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 全书查找替换：先预览命中，确认后批量改（自动备份，可还原）
private struct FindReplaceView: View {
    let book: Book
    let extracted: URL
    @Environment(\.dismiss) private var dismiss
    @State private var find = ""
    @State private var replacement = ""
    @State private var hits: [BookEditor.Hit] = []
    @State private var searched = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("查找") {
                    TextField("要找的文字（广告语/错字）", text: $find)
                }
                Section("替换为（留空 = 删除）") {
                    TextField("替换成的文字", text: $replacement)
                }
                Section {
                    Button("预览命中") { search() }
                        .disabled(find.isEmpty || busy)
                    if searched {
                        if hits.isEmpty {
                            Text("没有找到").foregroundStyle(.secondary)
                        } else {
                            Text("共 \(hits.reduce(0) { $0 + $1.count }) 处，分布在 \(hits.count) 个章节文件")
                                .font(.subheadline)
                            ForEach(hits.prefix(20)) { hit in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(hit.file) · \(hit.count) 处").font(.caption).foregroundStyle(.secondary)
                                    if !hit.context.isEmpty { Text(hit.context).font(.footnote) }
                                }
                            }
                            Button(replacement.isEmpty ? "全部删除" : "全部替换", role: .destructive) { apply() }
                                .disabled(busy)
                        }
                    }
                } footer: {
                    Text("只改正文文字，不碰图片和排版标记。修改前自动备份原文件，书架长按可「还原编辑」。")
                }
            }
            .navigationTitle("查找替换")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .alert("查找替换", isPresented: Binding(get: { message != nil },
                                                  set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) { dismiss() }
            } message: { Text(message ?? "") }
        }
    }

    private func search() {
        busy = true
        let root = extracted, needle = find
        Task {
            hits = await Task.detached(priority: .userInitiated) {
                BookEditor.preview(extracted: root, find: needle)
            }.value
            searched = true
            busy = false
        }
    }

    private func apply() {
        busy = true
        let root = extracted, needle = find, value = replacement
        Task {
            let total = await Task.detached(priority: .userInitiated) {
                BookEditor.replaceAll(extracted: root, find: needle, with: value)
            }.value
            busy = false
            message = "已修改 \(total) 处"
        }
    }
}
