import WebKit

extension ReaderEngine: WKNavigationDelegate {
    private func page(for webView: WKWebView) -> ReaderPage? {
        pages.first { $0.webView === webView }
    }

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
}
