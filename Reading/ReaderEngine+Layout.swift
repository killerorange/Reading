import SwiftUI
import WebKit

extension ReaderEngine {
    // MARK: - 排版

    private func options(for page: ReaderPage) -> [String: Any] {
        let size = container.bounds.size
        let safe = container.window?.safeAreaInsets ?? .zero
        return [
            "w": Double(size.width), "h": Double(size.height),
            "top": typography.topMargin ?? Double(max(safe.top, 24)),
            "bottom": typography.bottomMargin ?? Double(max(safe.bottom, 24)),
            "side": typography.sideMargin ?? 26.0, "zoom": zoom, "dark": dark,
            "fontSize": typography.fontSize ?? 13.0,
            "lineHeight": typography.lineHeight ?? 1.7,
            "paraSpacing": typography.paraSpacing ?? 0.4,
            "fullscreen": book.spine[page.spine].properties.contains("duokan-page-fullscreen"),
            "fontBase": "\(ReaderSchemeHandler.scheme)://book/\(ReaderSchemeHandler.fontPrefix)",
            "fontOverride": ReaderFont.overrideFamily,
            "fontFile": ReaderFont.customFile ?? "",
            "target": page.target.js,
            "marks": marksJS(for: book.spine[page.spine].path),
        ]
    }

    func layout(_ page: ReaderPage) {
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

    // MARK: - 设置与尺寸

    func sizeChanged() {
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

    /// 编辑写回后重排当前章（邻章预加载一并失效）
    /// 必须让 WebView 重新读文件：只重排的话，页面里还是改之前的 DOM
    func reloadChapter() {
        guard started, let current, current.spine >= 0 else { return }
        discardStaleLayouts()
        freeze(current)
        current.offset = offset
        load(current, current.spine, .offset(offset))
    }

    func reloadFont() {
        for page in pages { page.asHTML = false }
        if let current { load(current, current.spine, .offset(offset)) }
        discardStaleLayouts()
    }

    /// 缩放、深色或尺寸变化：预加载页作废，当前页原地重排
    private func invalidate() {
        discardStaleLayouts()
        if let current {
            freeze(current)
            current.target = .offset(offset)
            current.offset = offset
            layout(current)
        }
        if let waiting, waiting.page !== current {
            self.waiting = (waiting.page, waiting.target, false)
            load(waiting.page, waiting.page.spine, waiting.target)
        }
    }

    /// 版本号加一，当前页和等待页之外的预加载全部作废
    private func discardStaleLayouts() {
        revision += 1
        preloadTask?.cancel()
        dismissOverlay()
        for page in pages where page !== current && page !== waiting?.page {
            page.spine = -1
            page.token += 1
        }
    }

    /// 重排期间用截图盖住当前页
    private func freeze(_ current: ReaderPage) {
        if snapshot == nil, let view = current.webView.snapshotView(afterScreenUpdates: false) {
            view.frame = current.webView.frame
            container.addSubview(view)
            snapshot = view
        }
    }

    func setZoom(_ value: Double) {
        guard value != zoom else { return }
        zoom = value
        if started { invalidate() }
    }

    func setTypography(_ value: TypographySettings) {
        guard value != typography else { return }
        typography = value
        TypographyStore.save(value, bookKey: progressKey)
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

    func removeSnapshot() {
        snapshot?.removeFromSuperview()
        snapshot = nil
    }

    func startSpinner() {
        spinnerTask?.cancel()
        spinnerTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))   // 快的切换不闪指示器
            guard !Task.isCancelled else { return }
            self?.loading = true
        }
    }

    func stopSpinner() {
        spinnerTask?.cancel()
        loading = false
    }
}
