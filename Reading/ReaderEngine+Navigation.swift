import UIKit
import WebKit

extension ReaderEngine {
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

    func follow(_ href: String) {
        guard let url = URL(string: href), url.scheme == ReaderSchemeHandler.scheme else { return }
        open(path: String(url.path.drop(while: { $0 == "/" })), fragment: url.fragment?.removingPercentEncoding)
    }

    /// 选字时跨页后同步页码与进度
    func applySelectionTurn(_ value: Any) {
        guard let current else { return }
        store(value, in: current, keepOffset: false)
        offset = current.offset
        publish(current)
    }
}
