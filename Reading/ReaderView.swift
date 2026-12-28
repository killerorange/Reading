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
    @AppStorage("epub.dark") private var dark = false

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
                ReaderContent(engine: engine, zoom: $zoom, dark: $dark, close: { dismiss() })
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
        .preferredColorScheme(dark ? .dark : .light)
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
    @Binding var dark: Bool
    let close: () -> Void

    @State private var showTOC = false
    @State private var showTheme = false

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
                        barButton("深色", dark ? "sun.max" : "moon") { dark.toggle() }
                        barButton("主题", "textformat.size") { showTheme = true }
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
