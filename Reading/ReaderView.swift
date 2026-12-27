import SwiftUI

/// 阅读页入口。用法：.fullScreenCover(item:) { ReaderView(url: $0) }
struct ReaderView: View {
    let book: Book
    @EnvironmentObject private var store: LibraryStore

    @Environment(\.dismiss) private var dismiss
    @State private var engine: ReaderEngine?
    @State private var errorText: String?
    @State private var loading = false
    @AppStorage("epub.zoom") private var zoom = 1.0
    @AppStorage("epub.dark") private var dark = false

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
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.hidden, for: .navigationBar)
        .preferredColorScheme(dark ? .dark : .light)
        .task {
            guard engine == nil, !loading else { return }
            loading = true
            let source = store.extractedDirectory(book)
            let key = book.id.uuidString
            do {
                let parsed = try await Task.detached(priority: .userInitiated) {
                    try BookStore.open(source, key: key)
                }.value
                let created = ReaderEngine(book: parsed, zoom: zoom, dark: dark)
                let bookID = book.id
                created.onProgress = { [weak store] spine, page, count in
                    store?.updateProgress(bookID: bookID, spineIndex: spine, page: page, pageCount: count)
                }
                engine = created
            } catch {
                errorText = error.localizedDescription
            }
            loading = false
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
        .sheet(isPresented: $showTOC) { TOCView(engine: engine) }
        .sheet(isPresented: $showTheme) {
            ThemePanel(zoom: $zoom)
                .presentationDetents([.height(210)])
        }
        .alert("注释", isPresented: Binding(get: { engine.note != nil },
                                           set: { if !$0 { engine.note = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(engine.note ?? "")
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

private struct TOCView: View {
    @ObservedObject var engine: ReaderEngine
    @Environment(\.dismiss) private var dismiss

    private var currentID: Int? {
        let indexByPath = Dictionary(engine.book.spine.enumerated().map { ($1.path, $0) },
                                     uniquingKeysWith: { first, _ in first })
        return engine.book.toc.last { (indexByPath[$0.path] ?? .max) <= engine.spineIndex }?.id
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(engine.book.toc) { entry in
                    Button {
                        dismiss()
                        engine.open(path: entry.path, fragment: entry.fragment)
                    } label: {
                        Text(entry.title)
                            .padding(.leading, CGFloat(entry.depth) * 16)
                            .foregroundStyle(entry.id == currentID ? Color.accentColor : Color.primary)
                    }
                    .id(entry.id)
                }
                .overlay { if engine.book.toc.isEmpty { Text("本书没有目录") } }
                .onAppear { if let currentID { proxy.scrollTo(currentID, anchor: .center) } }
            }
            .navigationTitle(engine.book.title)
            .navigationBarTitleDisplayMode(.inline)
        }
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
                Text("\(Int((draft * 100).rounded()))%").monospacedDigit().frame(width: 52)
            }
            HStack {
                Text("亮度")
                Slider(value: $brightness, in: 0...1)
                    .onChange(of: brightness) { _, value in screen?.brightness = CGFloat(value) }
                Text("\(Int((brightness * 100).rounded()))%").monospacedDigit().frame(width: 52)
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
}
