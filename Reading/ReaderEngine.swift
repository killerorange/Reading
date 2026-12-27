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

        var js: [String: Any] {
            switch self {
            case .start: return ["type": "start"]
            case .last: return ["type": "last"]
            case .fragment(let id): return ["type": "fragment", "id": id]
            case .offset(let o): return ["type": "offset", "offset": o]
            case .restore(let p): return ["type": "restore", "page": p.page, "count": p.pageCount, "offset": p.offset]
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

    var onProgress: ((Int, Int, Int) -> Void)?
    @Published var showBars = false
    @Published var note: String?
    @Published private(set) var loading = false
    @Published private(set) var spineIndex = 0
    @Published private(set) var page = 0
    @Published private(set) var pageCount = 1

    private(set) var zoom: Double
    private(set) var dark: Bool

    private let progressKey: String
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

    init(book: EPUBBook, progressKey: String? = nil, zoom: Double, dark: Bool) {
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
        super.init()

        spineIndex = restored?.spineIndex ?? 0
        offset = restored?.offset ?? 0
        container.backgroundColor = backgroundColor
        container.onResize = { [weak self] in self?.sizeChanged() }

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        container.addGestureRecognizer(tap)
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
    }

    private func publish(_ shown: ReaderPage) {
        page = shown.page
        pageCount = shown.count
        BookStore.save(ReadingPosition(spineIndex: shown.spine, page: shown.page,
                                       pageCount: shown.count, offset: offset), for: progressKey)
        onProgress?(shown.spine, shown.page, shown.count)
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
            "side": 20.0, "zoom": zoom, "dark": dark,
            "fullscreen": book.spine[page.spine].properties.contains("duokan-page-fullscreen"),
            "fontBase": "\(ReaderSchemeHandler.scheme)://book/\(ReaderSchemeHandler.fontPrefix)",
            "target": page.target.js,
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
            show(spineIndex, restored.map { Target.restore($0) } ?? .start)
        }
    }

    /// 缩放、深色或尺寸变化：预加载页作废，当前页原地重排
    private func invalidate() {
        revision += 1
        preloadTask?.cancel()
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

    func open(path: String, fragment: String?) {
        guard let index = spineByPath[path] else { return }
        showBars = false
        queuedTurn = 0
        show(index, fragment.map { Target.fragment($0) } ?? .start)
    }

    // MARK: - 手势

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if showBars { showBars = false; return }
        guard let current else { return }
        let point = gesture.location(in: container)
        if waiting != nil || turning {
            zoneTap(point.x)     // 忙的时候不查链接，直接按区域处理
            return
        }
        current.webView.callAsyncJavaScript("return window.__reader.hit(x, y);",
                                            arguments: ["x": Double(point.x), "y": Double(point.y)],
                                            in: nil, in: world) { [weak self] result in
            guard let self else { return }
            let info = (try? result.get()) as? [String: Any]
            switch info?["kind"] as? String {
            case "note":
                self.note = info?["text"] as? String
            case "link":
                if let href = info?["href"] as? String, let url = URL(string: href),
                   url.scheme == ReaderSchemeHandler.scheme {
                    self.open(path: String(url.path.drop(while: { $0 == "/" })),
                              fragment: url.fragment?.removingPercentEncoding)
                }
            default:
                self.zoneTap(point.x)
            }
        }
    }

    private func zoneTap(_ x: CGFloat) {
        let ratio = x / max(1, container.bounds.width)
        if ratio < 0.3 { previousPage() }
        else if ratio > 0.7 { nextPage() }
        else { showBars = true }
    }

    @objc private func swiped(_ gesture: UISwipeGestureRecognizer) {
        showBars = false
        if gesture.direction == .left { nextPage() } else { previousPage() }
    }
}

extension ReaderEngine: UIGestureRecognizerDelegate {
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
