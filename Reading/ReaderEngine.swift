import SwiftUI
import WebKit
import Combine

/// 一个章节页面（一个 WKWebView）。引擎最多保留三个：当前、下一章、上一章。
@MainActor
private final class ReaderPage {
    let webView: WKWebView
    var spine = -1
    var revision = 0            // 排版时的设置版本（缩放/深色/尺寸）
    var token = 0               // 丢弃过期回调
    var ready = false
    var asHTML = false
    var target: ReaderEngine.Target = .start
    var page = 0
    var count = 1
    var offset = 0
    var notes: [PageNote] = []  // 当前页脚注热点
    var bodyFont: CGFloat = 13

    init(webView: WKWebView) { self.webView = webView }
}

/// 管理章节页面：预加载、分页、手势、进度。
@MainActor
final class ReaderEngine: NSObject, ObservableObject, WKNavigationDelegate {
    enum Target {
        case start, last
        case fragment(String)
        case offset(Int)
        case restore(ReadingPosition)
        case mark(TextAnchor)

        var js: [String: Any] {
            switch self {
            case .start: return ["type": "start"]
            case .last: return ["type": "last"]
            case .fragment(let id): return ["type": "fragment", "id": id]
            case .offset(let o): return ["type": "offset", "offset": o]
            case .restore(let p): return ["type": "restore", "page": p.page, "count": p.pageCount, "offset": p.offset]
            case .mark(let anchor): return ["type": "mark", "anchor": anchor.js]
            }
        }

        /// 恢复/重排时沿用已保存的字符偏移，避免反复缩放后漂移
        var keepsOffset: Bool {
            switch self {
            case .offset, .restore: return true
            default: return false
            }
        }
    }

    let book: EPUBBook
    let container = ReaderContainerView()

    @Published var showBars = false
    @Published var draft: NoteDraft?
    @Published var imagePreview: ImagePreview?
    @Published var editDraft: NoteDraft?
    @Published var editMessage: String?

    struct ImagePreview: Identifiable {
        let id = UUID()
        let data: Data
        let caption: String
    }
    @Published private(set) var loading = false
    @Published private(set) var spineIndex = 0
    @Published private(set) var page = 0
    @Published private(set) var pageCount = 1

    private(set) var zoom: Double
    private(set) var dark: Bool

    let progressKey: String
    let overlay = ReaderOverlayView(frame: .zero)
    let session: ReadingSession
    /// 进度变化回调（书架显示百分比等）
    var onProgress: ((_ spineIndex: Int, _ spineCount: Int, _ page: Int, _ pageCount: Int) -> Void)?
    var selecting = false
    var selectionBusy = false
    var pendingSelection: (body: String, arguments: [String: Any], finish: Bool)?
    var selectedText = ""
    var edgeTask: Task<Void, Never>?
    var edgeDirection = 0
    var finger = CGPoint.zero           // 手指位置（判断是否到边缘）
    var selectionPoint = CGPoint.zero   // 用来取字的位置
    private var storeWatch: AnyCancellable?
    private var jumpTarget: (spine: Int, anchor: TextAnchor)?
    private let schemeHandler: ReaderSchemeHandler
    private let world = WKContentWorld.defaultClient
    private let spineByPath: [String: Int]

    private var pages: [ReaderPage] = []
    private var current: ReaderPage?
    private var waiting: (page: ReaderPage, target: Target, needsJump: Bool)?
    private var queuedTurn = 0          // 加载中收到的翻页：+1 / -1
    private var turning = false
    private var revision = 0
    private var offset = 0
    private var started = false
    private var snapshot: UIView?
    private var spinnerTask: Task<Void, Never>?
    private var preloadTask: Task<Void, Never>?
    private let restored: ReadingPosition?

    init(book: EPUBBook, progressKey: String? = nil, jump: NoteLocation? = nil, zoom: Double, dark: Bool) {
        self.book = book
        self.progressKey = progressKey ?? book.key
        self.zoom = zoom
        self.dark = dark
        schemeHandler = ReaderSchemeHandler(root: book.rootURL)
        var map: [String: Int] = [:]
        for (i, item) in book.spine.enumerated() where map[item.path] == nil { map[item.path] = i }
        spineByPath = map
        if let saved = BookStore.position(for: progressKey ?? book.key), book.spine.indices.contains(saved.spineIndex) {
            restored = saved
        } else {
            restored = nil
        }
        session = ReadingSession(bookKey: progressKey ?? book.key, title: book.title)
        if let jump, let index = map[jump.chapterPath]
            ?? (book.spine.indices.contains(jump.spineIndex) ? jump.spineIndex : nil) {
            jumpTarget = (index, jump.anchor)
        }
        super.init()

        spineIndex = restored?.spineIndex ?? 0
        offset = restored?.offset ?? 0
        if let jumpTarget { spineIndex = jumpTarget.spine }
        container.backgroundColor = backgroundColor
        container.onResize = { [weak self] in self?.sizeChanged() }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        container.addGestureRecognizer(tap)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))
        press.minimumPressDuration = 0.4
        press.delegate = self
        container.addGestureRecognizer(press)
        tap.require(toFail: press)
        overlay.frame = container.bounds
        container.addSubview(overlay)
        overlay.onDragHandle = { [weak self] isStart, finger, phase in
            self?.dragHandle(isStart: isStart, finger: finger, phase: phase)
        }
        AnnotationStore.shared.saveCover(book.coverURL, bookKey: self.progressKey)
        storeWatch = AnnotationStore.shared.$books.dropFirst().sink { [weak self] books in
            self?.pushMarks(books)
        }
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
            swipe.direction = direction
            swipe.delegate = self
            container.addGestureRecognizer(swipe)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(memoryWarning),
                                               name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    /// 打开目录时算一次
    var currentTOCID: Int? {
        var result: Int?
        for entry in book.toc {
            if let index = spineByPath[entry.path], index <= spineIndex { result = entry.id }
        }
        return result
    }

    // MARK: - 页面池

    private var backgroundColor: UIColor { dark ? UIColor(white: 0.08, alpha: 1) : .white }

    private func makePage() -> ReaderPage {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: ReaderSchemeHandler.scheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.addUserScript(WKUserScript(
            source: ReaderScript.source, injectionTime: .atDocumentStart,
            forMainFrameOnly: true, in: .defaultClient))
        configuration.userContentController.addUserScript(WKUserScript(
            source: ReaderMarksScript.source, injectionTime: .atDocumentStart,
            forMainFrameOnly: true, in: .defaultClient))
        let webView = WKWebView(frame: container.bounds, configuration: configuration)
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = backgroundColor
        webView.scrollView.backgroundColor = backgroundColor
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.allowsLinkPreview = false
        webView.accessibilityElementsHidden = true
        // 手势都在 container 上；关掉网页自身交互，避免点链接时闪灰块和手势互相等待
        webView.isUserInteractionEnabled = false
        container.insertSubview(webView, at: 0)   // 垫在当前页下面，照常排版
        let page = ReaderPage(webView: webView)
        pages.append(page)
        return page
    }

    /// 找一个可以装新章节的页面：不动当前页，优先空闲的和离得远的
    private func freePage(keeping wanted: Set<Int> = []) -> ReaderPage? {
        let candidates = pages.filter { $0 !== current && $0 !== waiting?.page && !wanted.contains($0.spine) }
        if let idle = candidates.first(where: { $0.spine < 0 }) { return idle }
        if pages.count < 3 { return makePage() }
        return candidates.max { abs($0.spine - spineIndex) < abs($1.spine - spineIndex) }
    }

    private func load(_ page: ReaderPage, _ index: Int, _ target: Target, asHTML: Bool = false) {
        guard book.spine.indices.contains(index),
              let url = ReaderSchemeHandler.url(for: book.spine[index].path, asHTML: asHTML) else { return }
        page.spine = index
        page.target = target
        page.asHTML = asHTML
        page.ready = false
        page.token += 1
        page.revision = revision
        page.webView.load(URLRequest(url: url))
    }

    // MARK: - 显示章节

    /// 显示某章某位置。已预加载则立即切换，否则旧页留在屏幕上，加载好再换。
    private func show(_ index: Int, _ target: Target) {
        guard book.spine.indices.contains(index) else { return }
        preloadTask?.cancel()
        waiting = nil

        if let current, current.spine == index, current.ready, current.revision == revision {
            jump(current, target)
            return
        }
        startSpinner()
        if let hit = pages.first(where: { $0 !== current && $0.spine == index && $0.revision == revision }) {
            waiting = (hit, target, true)
            if hit.ready { jump(hit, target) }
        } else if let page = freePage() {
            waiting = (page, target, false)
            load(page, index, target)
        }
    }

    private func jump(_ page: ReaderPage, _ target: Target) {
        turning = true
        let token = page.token
        page.webView.callAsyncJavaScript("return await window.__reader.jump(t);",
                                         arguments: ["t": target.js], in: nil, in: world) { [weak self] result in
            guard let self else { return }
            self.turning = false
            guard token == page.token else { return }
            // 期间用户改选了别的章节，就丢弃这次结果
            if let waiting = self.waiting, waiting.page !== page { return }
            if self.waiting == nil, page !== self.current { return }
            if case .offset(let o) = target { page.offset = o }
            if case .success(let value) = result { self.store(value, in: page, keepOffset: target.keepsOffset) }
            self.present(page)
        }
    }

    private func present(_ page: ReaderPage) {
        current?.webView.accessibilityElementsHidden = true
        page.webView.accessibilityElementsHidden = false
        container.bringSubviewToFront(page.webView)
        current = page
        waiting = nil
        stopSpinner()
        removeSnapshot()
        dismissOverlay()
        container.bringSubviewToFront(overlay)
        pushMarks(to: page)

        spineIndex = page.spine
        offset = page.offset
        publish(page)

        let turn = queuedTurn
        queuedTurn = 0
        if turn > 0 { nextPage() } else if turn < 0 { previousPage() }
        schedulePreload()
    }

    private func store(_ value: Any, in page: ReaderPage, keepOffset: Bool) {
        guard let info = value as? [String: Any],
              let p = (info["page"] as? NSNumber)?.intValue,
              let c = (info["count"] as? NSNumber)?.intValue,
              let o = (info["offset"] as? NSNumber)?.intValue else { return }
        page.page = p
        page.count = c
        if !keepOffset { page.offset = o }
        page.bodyFont = CGFloat((info["font"] as? NSNumber)?.doubleValue ?? 13)
        page.notes = (info["notes"] as? [Any] ?? []).compactMap { item in
            guard let rect = Self.rect(item), let text = (item as? [String: Any])?["text"] as? String else { return nil }
            return PageNote(rect: rect, text: text)
        }
    }

    private func publish(_ shown: ReaderPage) {
        page = shown.page
        pageCount = shown.count
        BookStore.save(ReadingPosition(spineIndex: shown.spine, page: shown.page,
                                       pageCount: shown.count, offset: offset), for: progressKey)
        session.activity()
        onProgress?(shown.spine, book.spine.count, shown.page, shown.count)
    }

    // MARK: - 预加载

    private func schedulePreload() {
        preloadTask?.cancel()
        preloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))   // 让当前页先画完
            guard !Task.isCancelled else { return }
            self?.preload()
        }
    }

    private func preload() {
        guard waiting == nil, let current else { return }
        let wanted: [(Int, Target)] = [(current.spine + 1, .start), (current.spine - 1, .last)]
        let keep = Set(wanted.map(\.0))
        for (index, target) in wanted where book.spine.indices.contains(index) {
            if let existing = pages.first(where: { $0 !== current && $0.spine == index && $0.revision == revision }) {
                existing.target = target
            } else if let page = freePage(keeping: keep) {
                load(page, index, target)
            }
        }
    }

    @objc private func memoryWarning() {
        preloadTask?.cancel()
        for page in pages where page !== current && page !== waiting?.page {
            page.token += 1
            page.webView.stopLoading()
            page.webView.removeFromSuperview()
        }
        pages.removeAll { $0 !== current && $0 !== waiting?.page }
    }

    // MARK: - 排版

    private func options(for page: ReaderPage) -> [String: Any] {
        let size = container.bounds.size
        let safe = container.window?.safeAreaInsets ?? .zero
        return [
            "w": Double(size.width), "h": Double(size.height),
            "top": Double(max(safe.top, 24)), "bottom": Double(max(safe.bottom, 24)),
            "side": 26.0, "zoom": zoom, "dark": dark,
            "fullscreen": book.spine[page.spine].properties.contains("duokan-page-fullscreen"),
            "fontBase": "\(ReaderSchemeHandler.scheme)://book/\(ReaderSchemeHandler.fontPrefix)",
            "target": page.target.js,
            "marks": marksJS(for: book.spine[page.spine].path),
        ]
    }

    private func layout(_ page: ReaderPage) {
        guard page.spine >= 0 else { return }
        page.ready = false
        page.token += 1
        page.revision = revision
        let token = page.token
        let target = page.target
        page.webView.callAsyncJavaScript("return await window.__reader.layout(o);",
                                         arguments: ["o": options(for: page)], in: nil, in: world) { [weak self] result in
            guard let self, token == page.token else { return }
            switch result {
            case .success(let value):
                if (value as? [String: Any])?["parseError"] != nil, !page.asHTML {
                    self.load(page, page.spine, target, asHTML: true)   // XHTML 不规范时按 HTML 解析
                    return
                }
                if case .offset(let o) = target { page.offset = o }
                if case .restore(let saved) = target { page.offset = saved.offset }
                self.store(value, in: page, keepOffset: target.keepsOffset)
                page.ready = true
            case .failure(let error):
                print("Reader layout failed:", error)
                if self.waiting?.page !== page && page !== self.current {
                    page.spine = -1
                    return
                }
            }
            if let waiting = self.waiting, waiting.page === page {
                if waiting.needsJump { self.jump(page, waiting.target) } else { self.present(page) }
            } else if page === self.current {
                self.stopSpinner()
                self.removeSnapshot()
                self.pushMarks(to: page)
                self.offset = page.offset
                self.publish(page)
                self.schedulePreload()
            }
        }
    }

    private func page(for webView: WKWebView) -> ReaderPage? {
        pages.first { $0.webView === webView }
    }

    // MARK: - 设置与尺寸

    private func sizeChanged() {
        guard container.bounds.width > 0, container.window != nil else { return }
        pages.forEach { $0.webView.frame = container.bounds }
        if started {
            invalidate()
        } else {
            started = true
            if let jumpTarget {
                show(jumpTarget.spine, .mark(jumpTarget.anchor))
            } else {
                show(spineIndex, restored.map { Target.restore($0) } ?? .start)
            }
        }
    }

    /// 缩放、深色或尺寸变化：预加载页作废，当前页原地重排
    /// 编辑写回后重排当前章（邻章预加载一并失效）
    /// 必须让 WebView 重新读文件：只重排的话，页面里还是改之前的 DOM
    func reloadChapter() {
        guard started, let current, current.spine >= 0 else { return }
        revision += 1
        preloadTask?.cancel()
        dismissOverlay()
        for page in pages where page !== current && page !== waiting?.page {
            page.spine = -1
            page.token += 1
        }
        if snapshot == nil, let view = current.webView.snapshotView(afterScreenUpdates: false) {
            view.frame = current.webView.frame
            container.addSubview(view)
            snapshot = view
        }
        current.offset = offset
        load(current, current.spine, .offset(offset))
    }

    private func invalidate() {
        revision += 1
        preloadTask?.cancel()
        dismissOverlay()
        for page in pages where page !== current && page !== waiting?.page {
            page.spine = -1
            page.token += 1
        }
        if let current {
            if snapshot == nil, let view = current.webView.snapshotView(afterScreenUpdates: false) {
                view.frame = current.webView.frame
                container.addSubview(view)
                snapshot = view
            }
            current.target = .offset(offset)
            current.offset = offset
            layout(current)
        }
        if let waiting, waiting.page !== current {
            self.waiting = (waiting.page, waiting.target, false)
            load(waiting.page, waiting.page.spine, waiting.target)
        }
    }

    func setZoom(_ value: Double) {
        guard value != zoom else { return }
        zoom = value
        if started { invalidate() }
    }

    func setDark(_ value: Bool) {
        guard value != dark else { return }
        dark = value
        container.backgroundColor = backgroundColor
        for page in pages {
            page.webView.backgroundColor = backgroundColor
            page.webView.scrollView.backgroundColor = backgroundColor
        }
        if started { invalidate() }
    }

    private func removeSnapshot() {
        snapshot?.removeFromSuperview()
        snapshot = nil
    }

    private func startSpinner() {
        spinnerTask?.cancel()
        spinnerTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))   // 快的切换不闪指示器
            guard !Task.isCancelled else { return }
            self?.loading = true
        }
    }

    private func stopSpinner() {
        spinnerTask?.cancel()
        loading = false
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let page = page(for: webView) { layout(page) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    private func failed(_ webView: WKWebView, _ error: Error) {
        // 被新的加载顶掉的旧请求不算失败
        guard (error as NSError).code != NSURLErrorCancelled, let page = page(for: webView) else { return }
        page.spine = -1
        if waiting?.page === page {
            waiting = nil
            queuedTurn = 0
            stopSpinner()
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let page = page(for: webView) else { return }
        if page === current, page.spine >= 0 {
            load(page, page.spine, .offset(offset))
        } else if let waiting, waiting.page === page {
            self.waiting = (page, waiting.target, false)
            load(page, page.spine, waiting.target)
        } else {
            page.spine = -1
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // 链接点击由手势处理，取消默认导航避免跳两次
        if navigationAction.navigationType == .linkActivated { return .cancel }
        return navigationAction.request.url?.scheme == ReaderSchemeHandler.scheme ? .allow : .cancel
    }

    // MARK: - 翻页与跳转

    func nextPage() {
        if waiting != nil || turning { queuedTurn = 1; return }
        guard let current, current.ready else { return }
        if current.page + 1 < current.count { turn(to: current.page + 1) }
        else if current.spine + 1 < book.spine.count { show(current.spine + 1, .start) }
    }

    func previousPage() {
        if waiting != nil || turning { queuedTurn = -1; return }
        guard let current, current.ready else { return }
        if current.page > 0 { turn(to: current.page - 1) }
        else if current.spine > 0 { show(current.spine - 1, .last) }
    }

    private func turn(to newPage: Int) {
        guard let current else { return }
        dismissOverlay()
        turning = true
        let token = current.token
        current.webView.evaluateJavaScript("window.__reader.goto(\(newPage))", in: nil, in: world) { [weak self] result in
            guard let self else { return }
            self.turning = false
            if token == current.token, current === self.current, case .success(let value) = result {
                self.store(value, in: current, keepOffset: false)
                self.offset = current.offset
                self.publish(current)
            }
            let turn = self.queuedTurn
            self.queuedTurn = 0
            if turn > 0 { self.nextPage() } else if turn < 0 { self.previousPage() }
        }
    }

    /// 全文搜索跳转：按章内纯文本偏移定位
    func openSearch(path: String, offset: Int, length: Int = 0) {
        guard let index = spineByPath[path] else { return }
        showBars = false
        dismissOverlay()
        session.activity()
        queuedTurn = 0
        show(index, .offset(offset))
        guard length > 0 else { return }
        for delay in [0.7, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.script("return window.__reader.flash(offset, length);",
                             ["offset": offset, "length": length]) { _ in }
            }
        }
    }

    func open(path: String, fragment: String?) {
        guard let index = spineByPath[path] else { return }
        showBars = false
        dismissOverlay()
        session.activity()
        queuedTurn = 0
        show(index, fragment.map { Target.fragment($0) } ?? .start)
    }

    // MARK: - 手势

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        session.activity()
        if overlay.hasContent { clearSelection(); return }
        if showBars { showBars = false; return }
        guard current != nil else { return }
        let point = gesture.location(in: container)
        if waiting != nil || turning {
            zoneTap(point)     // 忙的时候不查内容，直接按区域处理
        } else if let note = footnote(at: point) {
            overlay.showNote(note.text, from: note.rect, fontSize: max(12, (current?.bodyFont ?? 13) * 0.85))
        } else {
            contentTap(at: point)
        }
    }

    /// 热区至少 44×44，取最近的一个
    private func footnote(at point: CGPoint) -> PageNote? {
        func distance(_ n: PageNote) -> CGFloat { hypot(point.x - n.rect.midX, point.y - n.rect.midY) }
        return current?.notes
            .filter { abs(point.x - $0.rect.midX) <= max(22, $0.rect.width / 2)
                && abs(point.y - $0.rect.midY) <= max(22, $0.rect.height / 2) }
            .min { distance($0) < distance($1) }
    }

    /// 选字时跨页后同步页码与进度
    func applySelectionTurn(_ value: Any) {
        guard let current else { return }
        store(value, in: current, keepOffset: false)
        offset = current.offset
        publish(current)
    }

    func zoneTap(_ point: CGPoint) {
        let ratio = point.x / max(1, container.bounds.width)
        if ratio < 0.3 { galleryOrTurn(-1, at: point) }
        else if ratio > 0.7 { galleryOrTurn(1, at: point) }
        else { openImageOrBars(at: point) }
    }

    /// 中间区域点中图片（画廊图/正文大图）全屏查看，否则呼出工具栏
    private func openImageOrBars(at point: CGPoint) {
        guard waiting == nil, !turning, current?.ready == true else { showBars = true; return }
        script("return window.__reader.imageAt(x, y);",
               ["x": Double(point.x), "y": Double(point.y)]) { [weak self] info in
            guard let self else { return }
            guard let src = info?["src"] as? String,
                  let url = URL(string: src),
                  let data = try? Data(contentsOf: self.book.rootURL.appendingPathComponent(
                      String(url.path.drop(while: { $0 == "/" })).removingPercentEncoding ?? "")) else {
                self.showBars = true
                return
            }
            self.imagePreview = ImagePreview(data: data, caption: info?["caption"] as? String ?? "")
        }
    }

    /// 当前页有图集画廊时先切图，切不动（或没有画廊）才翻页
    private func galleryOrTurn(_ dir: Int, at point: CGPoint) {
        guard waiting == nil, !turning, current?.ready == true else {
            if dir > 0 { nextPage() } else { previousPage() }
            return
        }
        script("return window.__reader.galleryStep(dir, x, y);",
               ["dir": dir, "x": Double(point.x), "y": Double(point.y)]) { [weak self] info in
            guard let self else { return }
            if (info?["moved"] as? Bool) == true { return }
            if dir > 0 { self.nextPage() } else { self.previousPage() }
        }
    }

    func follow(_ href: String) {
        guard let url = URL(string: href), url.scheme == ReaderSchemeHandler.scheme else { return }
        open(path: String(url.path.drop(while: { $0 == "/" })), fragment: url.fragment?.removingPercentEncoding)
    }

    @objc private func swiped(_ gesture: UISwipeGestureRecognizer) {
        session.activity()
        if selecting { return }
        showBars = false
        dismissOverlay()
        galleryOrTurn(gesture.direction == .left ? 1 : -1, at: gesture.location(in: container))
    }

    // MARK: - 页面脚本与高亮

    var canSelect: Bool { !showBars && !turning && waiting == nil && current?.ready == true }
    var currentSpine: Int? { current?.spine }

    /// 在当前页执行脚本
    func script(_ body: String, _ arguments: [String: Any] = [:], done: @escaping @MainActor ([String: Any]?) -> Void) {
        guard let current, current.ready else { return done(nil) }
        current.webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: world) { result in
            done((try? result.get()) as? [String: Any])
        }
    }

    private func dismissOverlay() {
        stopEdgeTurning()
        selecting = false
        pendingSelection = nil
        overlay.dismiss()
    }

    private func pushMarks(to page: ReaderPage, books: [String: BookAnnotations]? = nil) {
        guard page.ready, book.spine.indices.contains(page.spine) else { return }
        page.webView.callAsyncJavaScript("window.__marks.draw(marks, dark);",
                                         arguments: ["marks": marksJS(for: book.spine[page.spine].path, books: books),
                                                     "dark": dark],
                                         in: nil, in: world) { _ in }
    }

    private func pushMarks(_ books: [String: BookAnnotations]) {
        pages.forEach { pushMarks(to: $0, books: books) }
    }

    func chapterTitle(_ spine: Int) -> String {
        var title = ""
        for entry in book.toc {
            guard let index = spineByPath[entry.path], index <= spine else { continue }
            // 同一文件含多个小节时取第一个
            if index == spine { return entry.title }
            title = entry.title
        }
        return title
    }
}

extension ReaderEngine: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 菜单、手柄、气泡上的触摸不算翻页
        !(touch.view?.isDescendant(of: overlay) ?? false)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

final class ReaderContainerView: UIView {
    var onResize: (() -> Void)?
    private var lastSize = CGSize.zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 0, bounds.size != lastSize else { return }
        lastSize = bounds.size
        onResize?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }
}
