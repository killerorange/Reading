import SwiftUI
import WebKit
import Combine

/// 持有 WKWebView：加载章节、分页、手势、进度。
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
    }

    let book: EPUBBook
    let container = ReaderContainerView()

    var onProgress: ((Int, Int, Int) -> Void)?
    @Published var showBars = false
    @Published var note: String?
    @Published private(set) var spineIndex = 0
    @Published private(set) var page = 0
    @Published private(set) var pageCount = 1

    private(set) var zoom: Double
    private(set) var dark: Bool

    private let webView: WKWebView
    private let world = WKContentWorld.defaultClient
    private var offset = 0
    private var target: Target = .start
    private var busy = true
    private var started = false
    private var generation = 0
    private var asHTML = false
    private var snapshot: UIView?

    init(book: EPUBBook, zoom: Double, dark: Bool) {
        self.book = book
        self.zoom = zoom
        self.dark = dark

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(ReaderSchemeHandler(root: book.rootURL),
                                          forURLScheme: ReaderSchemeHandler.scheme)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.userContentController.addUserScript(WKUserScript(
            source: ReaderScript.source, injectionTime: .atDocumentStart,
            forMainFrameOnly: true, in: .defaultClient))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.allowsLinkPreview = false
        applyBackground()

        container.webView = webView
        container.addSubview(webView)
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

        if let saved = BookStore.position(for: book.key), book.spine.indices.contains(saved.spineIndex) {
            spineIndex = saved.spineIndex
            offset = saved.offset
            target = .restore(saved)
        }
    }

    // MARK: - 加载与排版

    private func sizeChanged() {
        guard container.bounds.width > 0, container.window != nil else { return }
        if !started {
            started = true
            load(spineIndex, target)
        } else if !busy {
            relayout()
        } else {
            load(spineIndex, target)
        }
    }

    private func load(_ index: Int, _ newTarget: Target, asHTML: Bool = false) {
        guard book.spine.indices.contains(index),
              let url = ReaderSchemeHandler.url(for: book.spine[index].path, asHTML: asHTML) else { return }
        // 换章时用旧页面截图盖住，避免白屏闪烁
        if snapshot == nil, !busy, let view = webView.snapshotView(afterScreenUpdates: false) {
            view.frame = webView.frame
            container.addSubview(view)
            snapshot = view
        }
        busy = true
        generation += 1
        spineIndex = index
        target = newTarget
        self.asHTML = asHTML
        webView.alpha = 0
        webView.load(URLRequest(url: url))
    }

    private func options(_ target: Target) -> [String: Any] {
        let size = container.bounds.size
        let safe = container.window?.safeAreaInsets ?? .zero
        return [
            "w": Double(size.width), "h": Double(size.height),
            "top": Double(max(safe.top, 24)), "bottom": Double(max(safe.bottom, 24)),
            "side": 20.0, "zoom": zoom, "dark": dark,
            "fullscreen": book.spine[spineIndex].properties.contains("duokan-page-fullscreen"),
            "fontBase": "\(ReaderSchemeHandler.scheme)://book/\(ReaderSchemeHandler.fontPrefix)",
            "target": target.js,
        ]
    }

    private func relayout() {
        // 保留 offset 不更新，反复缩放也不会漂移
        runLayout(.offset(offset), keepOffset: true)
    }

    private func runLayout(_ target: Target, keepOffset: Bool) {
        busy = true
        generation += 1
        let current = generation
        webView.callAsyncJavaScript("return await window.__reader.layout(o);",
                                    arguments: ["o": options(target)], in: nil, in: world) { [weak self] result in
            guard let self, current == self.generation else { return }
            switch result {
            case .success(let value):
                let info = value as? [String: Any]
                if info?["parseError"] != nil, !self.asHTML {
                    self.load(self.spineIndex, self.target, asHTML: true)   // XHTML 不规范时按 HTML 解析
                    return
                }
                self.update(info, keepOffset: keepOffset)
            case .failure(let error):
                print("Reader layout failed:", error)
            }
            self.finishLoading()
        }
    }

    private func finishLoading() {
        busy = false
        webView.alpha = 1
        snapshot?.removeFromSuperview()
        snapshot = nil
    }

    private func update(_ info: [String: Any]?, keepOffset: Bool = false) {
        guard let info,
              let p = (info["page"] as? NSNumber)?.intValue,
              let c = (info["count"] as? NSNumber)?.intValue,
              let o = (info["offset"] as? NSNumber)?.intValue else { return }
        page = p
        pageCount = c
        if !keepOffset { offset = o }
        BookStore.save(ReadingPosition(spineIndex: spineIndex, page: p, pageCount: c, offset: offset), for: book.key)
        onProgress?(spineIndex, p, c)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 恢复进度时沿用保存的 offset
        let keep: Bool
        if case .restore = target { keep = true } else { keep = false }
        runLayout(target, keepOffset: keep)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoading()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishLoading()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        busy = true
        load(spineIndex, .offset(offset))
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        // 链接/脚注点击由手势 hit() 统一处理，取消 WebView 默认导航防双重跳转
        if navigationAction.navigationType == .linkActivated { return .cancel }
        return navigationAction.request.url?.scheme == ReaderSchemeHandler.scheme ? .allow : .cancel
    }

    // MARK: - 翻页与跳转

    func nextPage() {
        guard !busy else { return }
        if page + 1 < pageCount { turn(to: page + 1) }
        else if spineIndex + 1 < book.spine.count { load(spineIndex + 1, .start) }
    }

    func previousPage() {
        guard !busy else { return }
        if page > 0 { turn(to: page - 1) }
        else if spineIndex > 0 { load(spineIndex - 1, .last) }
    }

    private func turn(to newPage: Int) {
        busy = true
        webView.evaluateJavaScript("window.__reader.goto(\(newPage))", in: nil, in: world) { [weak self] result in
            guard let self else { return }
            if case .success(let value) = result { self.update(value as? [String: Any]) }
            self.busy = false
        }
    }

    func open(path: String, fragment: String?) {
        guard let index = book.spineIndex(of: path) else { return }
        showBars = false
        if index == spineIndex, !busy {
            var arguments: [String: Any] = [:]
            if let fragment { arguments["id"] = fragment }
            webView.callAsyncJavaScript(fragment == nil ? "return window.__reader.goto(0);"
                                        : "return window.__reader.fragment(id);",
                                        arguments: arguments,
                                        in: nil, in: world) { [weak self] result in
                if case .success(let value) = result { self?.update(value as? [String: Any]) }
            }
        } else {
            load(index, fragment.map { Target.fragment($0) } ?? .start)
        }
    }

    // MARK: - 设置

    func setZoom(_ value: Double) {
        guard value != zoom else { return }
        zoom = value
        if started { relayout() }
    }

    func setDark(_ value: Bool) {
        guard value != dark else { return }
        dark = value
        applyBackground()
        if started { relayout() }
    }

    private func applyBackground() {
        let color: UIColor = dark ? UIColor(white: 0.08, alpha: 1) : .white
        container.backgroundColor = color
        webView.backgroundColor = color
        webView.scrollView.backgroundColor = color
    }

    // MARK: - 手势

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if showBars { showBars = false; return }
        guard !busy else { return }
        let point = gesture.location(in: webView)
        webView.callAsyncJavaScript("return window.__reader.hit(x, y);",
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
                let x = point.x / max(1, self.webView.bounds.width)
                if x < 0.3 { self.previousPage() }
                else if x > 0.7 { self.nextPage() }
                else { self.showBars = true }
            }
        }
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
    weak var webView: WKWebView?
    var onResize: (() -> Void)?
    private var lastSize = CGSize.zero

    override func layoutSubviews() {
        super.layoutSubviews()
        webView?.frame = bounds
        notifyIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    private func notifyIfNeeded() {
        guard window != nil, bounds.width > 0, bounds.size != lastSize else { return }
        lastSize = bounds.size
        onResize?()
    }
}
