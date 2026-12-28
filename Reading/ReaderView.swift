import SwiftUI

/// 阅读页入口。用法：.fullScreenCover(item:) { ReaderView(url:progressKey:) }
struct ReaderView: View {
    let url: URL
    /// 进度存储键。传书籍 UUID 字符串；不传则用文件名+大小。
    var progressKey: String? = nil
    /// 从笔记列表打开时传入
    var jump: NoteLocation? = nil
    var onProgress: ((_ spineIndex: Int, _ spineCount: Int, _ page: Int, _ pageCount: Int) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var engine: ReaderEngine?
    @State private var errorText: String?
    @AppStorage("epub.zoom") private var zoom = 1.0
    @AppStorage("app.appearance") private var appearance = "system"
    @Environment(\.colorScheme) private var colorScheme
    private var dark: Bool { appearance == "dark" || (appearance == "system" && colorScheme == .dark) }

    init(url: URL, progressKey: String? = nil, jump: NoteLocation? = nil,
         onProgress: ((_ spineIndex: Int, _ spineCount: Int, _ page: Int, _ pageCount: Int) -> Void)? = nil) {
        self.url = url
        self.progressKey = progressKey
        self.jump = jump
        self.onProgress = onProgress
    }

    var body: some View {
        ZStack {
            (dark ? Color(white: 0.08) : Color.white).ignoresSafeArea()
            if let engine {
                ReaderContent(engine: engine, zoom: $zoom, dark: dark, toggleDark: { appearance = dark ? "light" : "dark" }, close: { dismiss() })
            } else if let errorText {
                VStack(spacing: 16) {
                    Text(errorText).multilineTextAlignment(.center)
                    Button("返回") { dismiss() }
                }
                .padding()
            } else {
                ProgressView("正在打开…")
            }
        }
        .persistentSystemOverlays(.hidden)
        .onAppear { engine?.session.start() }
        .onDisappear { engine?.session.stop() }
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.hidden, for: .navigationBar)
        
        .task {
            guard engine == nil else { return }
            let source = url
            do {
                let book = try await Task.detached(priority: .userInitiated) {
                    try BookStore.open(source)
                }.value
                guard !Task.isCancelled else { return }
                let created = ReaderEngine(book: book, progressKey: progressKey, jump: jump, zoom: zoom, dark: dark)
                created.onProgress = onProgress
                created.session.start()
                engine = created
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

private struct ReaderContent: View {
    @ObservedObject var engine: ReaderEngine
    @Binding var zoom: Double
    let dark: Bool
    let toggleDark: () -> Void
    let close: () -> Void

    @State private var showTOC = false
    @State private var showTheme = false
    @State private var showMore = false
    @State private var showSearch = false

    var body: some View {
        ZStack {
            ReaderWebView(engine: engine).ignoresSafeArea()
            if engine.loading {
                ProgressView()
                    .controlSize(.large)
                    .padding(20)
                    .glassEffect(.regular, in: .rect(cornerRadius: 16))
                    .allowsHitTesting(false)
            }
            if engine.showBars {
                VStack {
                    HStack {
                        Button(action: close) {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44)
                        }
                        .glassEffect(.regular.interactive(), in: .circle)
                        Spacer()
                        Text("\(engine.page + 1) / \(engine.pageCount)")
                            .font(.footnote.monospacedDigit())
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .glassEffect()
                    }
                    Spacer()
                    HStack {
                        barButton("目录", "list.bullet") { showTOC = true }
                        barButton("深色", dark ? "sun.max" : "moon") { toggleDark() }
                        barButton("主题", "textformat.size") { showTheme = true }
                        barButton("更多", "ellipsis.circle") { showMore = true }
                    }
                    .padding(.vertical, 8)
                    .glassEffect()
                }
                .padding(.horizontal, 16)
                .foregroundStyle(.primary)
            }
        }
        .statusBarHidden(!engine.showBars)
        .onChange(of: dark) { _, value in engine.setDark(value) }
        .onChange(of: zoom) { _, value in engine.setZoom(value) }
        .sheet(isPresented: $showTOC) {
            // 只传值，不观察 engine：翻页、换章不会让上千行目录重算
            TOCView(title: engine.book.title, entries: engine.book.toc, currentID: engine.currentTOCID) { entry in
                showTOC = false
                engine.open(path: entry.path, fragment: entry.fragment)
            }
        }
        .sheet(isPresented: $showMore) {
            MorePanel { showMore = false; showSearch = true }
                .presentationDetents([.height(220)])
        }
        .sheet(isPresented: $showSearch) {
            BookSearchView(engine: engine)
        }
        .sheet(isPresented: $showTheme) {
            ThemePanel(zoom: $zoom)
                .presentationDetents([.height(210)])
        }
        .fullScreenCover(item: $engine.imagePreview) { preview in
            ImagePreviewView(preview: preview)
        }
        .sheet(item: $engine.editDraft) { draft in
            NoteEditorView(quote: draft.quote, initial: draft.initial, title: "编辑", onSave: draft.save)
        }
        .alert("编辑", isPresented: Binding(get: { engine.editMessage != nil },
                                           set: { if !$0 { engine.editMessage = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(engine.editMessage ?? "") }
        .sheet(item: $engine.draft) { draft in
            NoteEditorView(quote: draft.quote, initial: draft.initial,
                           onTyping: { engine.session.activity() }, onSave: draft.save)
        }
    }

    private func barButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
    }
}

/// 图片全屏查看：双指缩放、拖动，底部图题与分享（可存相册）
private struct ImagePreviewView: View {
    let preview: ReaderEngine.ImagePreview
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image = UIImage(data: preview.data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(MagnificationGesture()
                        .onChanged { scale = min(6, max(1, lastScale * $0)) }
                        .onEnded { _ in lastScale = scale; if scale == 1 { offset = .zero; lastOffset = .zero } })
                    .simultaneousGesture(DragGesture()
                        .onChanged { if scale > 1 { offset = CGSize(width: lastOffset.width + $0.translation.width,
                                                                    height: lastOffset.height + $0.translation.height) } }
                        .onEnded { _ in lastOffset = offset })
                    .onTapGesture(count: 2) {
                        withAnimation { scale = scale > 1 ? 1 : 2.5; lastScale = scale; offset = .zero; lastOffset = .zero }
                    }
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                }
                Spacer()
                HStack(alignment: .bottom) {
                    if !preview.caption.isEmpty {
                        Text(preview.caption).font(.footnote).foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    if let image = UIImage(data: preview.data) {
                        ShareLink(item: Image(uiImage: image),
                                  preview: SharePreview(preview.caption.isEmpty ? "图片" : preview.caption,
                                                        image: Image(uiImage: image))) {
                            Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        }
                        .glassEffect(.regular.interactive(), in: .circle)
                    }
                }
            }
            .padding(.horizontal, 16)
            .foregroundStyle(.white)
        }
        .statusBarHidden()
    }
}

private struct ReaderWebView: UIViewRepresentable {
    let engine: ReaderEngine
    func makeUIView(context: Context) -> ReaderContainerView { engine.container }
    func updateUIView(_ uiView: ReaderContainerView, context: Context) {}
}

private struct TOCView: View {
    let title: String
    let entries: [EPUBTOCEntry]
    let currentID: Int?
    let select: (EPUBTOCEntry) -> Void

    var body: some View {
        NavigationStack {
            TOCTable(entries: entries, currentID: currentID, select: select)
                .ignoresSafeArea(edges: .bottom)
                .overlay { if entries.isEmpty { Text("本书没有目录") } }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// UITableView：只创建可见行，按行号直接定位，上千章也能立即打开。
private struct TOCTable: UIViewRepresentable {
    let entries: [EPUBTOCEntry]
    let currentID: Int?
    let select: (EPUBTOCEntry) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITableView {
        let table = InitialScrollTableView(frame: .zero, style: .plain)
        table.rowHeight = 52                // 定高，免去逐行估算
        table.estimatedRowHeight = 0
        table.backgroundColor = .clear
        table.initialRow = currentID        // id 即数组下标
        table.register(UITableViewCell.self, forCellReuseIdentifier: "toc")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        return table
    }

    func updateUIView(_ table: UITableView, context: Context) {}

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        let parent: TOCTable
        init(_ parent: TOCTable) { self.parent = parent }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            parent.entries.count
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "toc", for: indexPath)
            let entry = parent.entries[indexPath.row]
            var content = cell.defaultContentConfiguration()
            content.text = entry.title
            content.textProperties.numberOfLines = 2
            content.textProperties.color = entry.id == parent.currentID ? .tintColor : .label
            content.directionalLayoutMargins.leading = 16 + CGFloat(entry.depth) * 16
            cell.contentConfiguration = content
            cell.backgroundColor = .clear
            return cell
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: false)
            parent.select(parent.entries[indexPath.row])
        }
    }
}

/// 首次有尺寸时滚到当前章。
private final class InitialScrollTableView: UITableView {
    var initialRow: Int?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let row = initialRow, bounds.height > 0, row < numberOfRows(inSection: 0) else { return }
        initialRow = nil
        scrollToRow(at: IndexPath(row: row, section: 0), at: .middle, animated: false)
    }
}

private struct ThemePanel: View {
    @Binding var zoom: Double
    @State private var draft = 1.0
    @State private var brightness = 0.5
    @State private var screen: UIScreen?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("缩放")
                Slider(value: $draft, in: 0.8...1.6, step: 0.05) { editing in
                    if !editing { zoom = draft }   // 松手后再排版
                }
                percent(draft)
            }
            HStack {
                Text("亮度")
                Slider(value: $brightness, in: 0...1)
                    .onChange(of: brightness) { _, value in screen?.brightness = CGFloat(value) }
                percent(brightness)
            }
        }
        .padding(24)
        .onAppear {
            draft = zoom
            screen = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first?.screen
            brightness = Double(screen?.brightness ?? 0.5)
        }
    }

    private func percent(_ value: Double) -> some View {
        Text("\(Int((value * 100).rounded()))%")
            .monospacedDigit()
            .frame(width: 52, alignment: .trailing)   // 两行定宽右对齐
    }
}

/// 「更多」子目录：功能格子，后续新功能往这里加
private struct MorePanel: View {
    let openSearch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("更多").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 16) {
                Button(action: openSearch) {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 22))
                            .frame(width: 56, height: 56)
                            .background(Color(.secondarySystemBackground), in: Circle())
                            .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
                        Text("全文搜索").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemGroupedBackground))
    }
}

/// 全文搜索：按章分组、关键词蓝字，点结果跳到原文
private struct BookSearchView: View {
    @ObservedObject var engine: ReaderEngine
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [BookSearch.Result] = []
    @State private var searched = false
    @State private var busy = false
    @FocusState private var focused: Bool

    private var groups: [(title: String, items: [BookSearch.Result])] {
        var order: [String] = []
        var map: [String: [BookSearch.Result]] = [:]
        for result in results {
            if map[result.chapterTitle] == nil { order.append(result.chapterTitle) }
            map[result.chapterTitle, default: []].append(result)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if busy {
                    ProgressView("搜索中…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searched && results.isEmpty {
                    ContentUnavailableView("没有找到", systemImage: "magnifyingglass",
                                           description: Text("换个关键词试试"))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(groups, id: \.title) { group in
                                Text(group.title).font(.headline)
                                ForEach(group.items) { result in
                                    Button {
                                        dismiss()
                                        engine.openSearch(path: result.chapterPath, offset: result.offset, length: result.match.count)
                                    } label: {
                                        Text(attributed(result))
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(14)
                                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("全文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜索全书")
            .onSubmit(of: .search) { search() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("搜索") { search() }.disabled(query.isEmpty || busy)
                }
            }
        }
    }

    private func attributed(_ result: BookSearch.Result) -> AttributedString {
        var text = AttributedString(result.before)
        var match = AttributedString(result.match)
        match.foregroundColor = .blue
        text += match
        text += AttributedString(result.after)
        return text
    }

    private func search() {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return }
        busy = true
        let root = engine.book.rootURL
        let chapters = engine.book.spine.enumerated().map {
            (path: $0.element.path, title: engine.chapterTitle($0.offset))
        }
        Task {
            results = await Task.detached(priority: .userInitiated) {
                BookSearch.search(extracted: root, chapters: chapters, query: needle)
            }.value
            searched = true
            busy = false
        }
    }
}
