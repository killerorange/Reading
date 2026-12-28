import WebKit

/// 一个章节页面（一个 WKWebView）。引擎最多保留三个：当前、下一章、上一章。
@MainActor
final class ReaderPage {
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
