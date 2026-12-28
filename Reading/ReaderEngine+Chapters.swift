import SwiftUI
import WebKit

extension ReaderEngine {
    // MARK: - 页面池

    var backgroundColor: UIColor { dark ? UIColor(white: 0.08, alpha: 1) : .white }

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

    func load(_ page: ReaderPage, _ index: Int, _ target: Target, asHTML: Bool = false) {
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
    func show(_ index: Int, _ target: Target) {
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

    func jump(_ page: ReaderPage, _ target: Target) {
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

    func present(_ page: ReaderPage) {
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

    func store(_ value: Any, in page: ReaderPage, keepOffset: Bool) {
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

    func publish(_ shown: ReaderPage) {
        page = shown.page
        pageCount = shown.count
        BookStore.save(ReadingPosition(spineIndex: shown.spine, page: shown.page,
                                       pageCount: shown.count, offset: offset), for: progressKey)
        session.activity()
        onProgress?(shown.spine, book.spine.count, shown.page, shown.count)
    }

    // MARK: - 预加载

    func schedulePreload() {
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

    @objc func memoryWarning() {
        preloadTask?.cancel()
        for page in pages where page !== current && page !== waiting?.page {
            page.token += 1
            page.webView.stopLoading()
            page.webView.removeFromSuperview()
        }
        pages.removeAll { $0 !== current && $0 !== waiting?.page }
    }
}
