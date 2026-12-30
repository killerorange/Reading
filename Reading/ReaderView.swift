import SwiftUI

/// 阅读页入口。用法：.fullScreenCover(item:) { ReaderView(url:progressKey:) }
struct ReaderView: View {
    let url: URL
    /// 进度存储键。传书籍 UUID 字符串；不传则用文件名+大小。
    var progressKey: String? = nil
    /// 从笔记列表打开时传入
    var jump: NoteLocation? = nil
    /// 书架现名（改名后目录标题同步），不传用书内元数据
    var displayTitle: String? = nil
    var onProgress: ((_ spineIndex: Int, _ spineCount: Int, _ page: Int, _ pageCount: Int) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var engine: ReaderEngine?
    @State private var errorText: String?
    @AppStorage("epub.zoom") private var zoom = 1.0
    @AppStorage(AppAppearance.key) private var appearance = "system"
    @Environment(\.colorScheme) private var colorScheme
    private var dark: Bool { AppAppearance.isDark(appearance, system: colorScheme) }

    init(url: URL, progressKey: String? = nil, jump: NoteLocation? = nil, displayTitle: String? = nil,
         onProgress: ((_ spineIndex: Int, _ spineCount: Int, _ page: Int, _ pageCount: Int) -> Void)? = nil) {
        self.url = url
        self.progressKey = progressKey
        self.jump = jump
        self.displayTitle = displayTitle
        self.onProgress = onProgress
    }

    var body: some View {
        ZStack {
            (dark ? Color(white: 0.08) : Color.white).ignoresSafeArea()
            if let engine {
                ReaderContent(engine: engine, zoom: $zoom, dark: dark, displayTitle: displayTitle, toggleDark: { appearance = dark ? "light" : "dark" }, close: { dismiss() })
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
    let displayTitle: String?
    let toggleDark: () -> Void
    let close: () -> Void

    @State private var showTOC = false
    @State private var showTheme = false
    @State private var showMore = false
    @State private var showSearch = false
    @State private var showTypography = false
    @State private var showFont = false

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
            TOCView(title: displayTitle ?? engine.book.title, entries: engine.book.toc, currentID: engine.currentTOCID) { entry in
                showTOC = false
                engine.open(path: entry.path, fragment: entry.fragment)
            }
        }
        .sheet(isPresented: $showMore) {
            MorePanel(openSearch: { showMore = false; showSearch = true },
                      openTypography: { showMore = false; showTypography = true },
                      openFont: { showMore = false; showFont = true })
                .presentationDetents([.height(220)])
                .preferredColorScheme(dark ? .dark : .light)
        }
        .sheet(isPresented: $showTypography) {
            TypographyPanel(engine: engine)
                .presentationDetents([.height(460)])
                .preferredColorScheme(dark ? .dark : .light)
        }
        .sheet(isPresented: $showFont) {
            FontPanel { engine.reloadFont() }
                .preferredColorScheme(dark ? .dark : .light)
        }
        .sheet(isPresented: $showSearch) {
            BookSearchView(engine: engine)
                .preferredColorScheme(dark ? .dark : .light)
        }
        .sheet(isPresented: $showTheme) {
            ThemePanel(zoom: $zoom)
                .presentationDetents([.height(210)])
                .preferredColorScheme(dark ? .dark : .light)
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

private struct ReaderWebView: UIViewRepresentable {
    let engine: ReaderEngine
    func makeUIView(context: Context) -> ReaderContainerView { engine.container }
    func updateUIView(_ uiView: ReaderContainerView, context: Context) {}
}
