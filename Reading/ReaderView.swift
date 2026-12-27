import SwiftUI
import WebKit

struct ReaderView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let bookID: UUID

    init(book: Book) {
        bookID = book.id
        _spineIndex = State(initialValue: min(book.spineIndex, max(0, book.spine.count - 1)))
        _page = State(initialValue: book.page)
        _pageCount = State(initialValue: max(1, book.pageCount))
        _initialPage = State(initialValue: book.page)
    }

    @State private var spineIndex: Int = 0
    @State private var page: Int = 0
    @State private var pageCount: Int = 1
    @State private var showChrome = false
    @State private var showTOC = false
    @State private var initialPage: Int = 0
    @State private var fragment: String?

    private var book: Book? { store.book(withID: bookID) }

    var body: some View {
        ZStack {
            Color.white.ignoresSafeArea()
            if let book, book.spine.indices.contains(spineIndex) {
                let root = store.extractedDirectory(book)
                WebReader(
                    fileURL: root.appendingPathComponent(book.spine[spineIndex]),
                    rootURL: root,
                    initialPage: initialPage,
                    fragment: fragment,
                    onReady: { pages, current in
                        pageCount = max(1, pages)
                        page = current
                        saveProgress()
                    },
                    onPageChange: { current in
                        page = current
                        saveProgress()
                    },
                    onTap: handleTap,
                    onOpenChapter: { index in
                        openChapter(index, page: 0)
                    },
                    spine: book.spine
                )
                .ignoresSafeArea()
            }
            if showChrome {
                chrome
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .statusBarHidden(true)
        .sheet(isPresented: $showTOC) {
            tocSheet
        }
    }

    private var chrome: some View {
        VStack {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.headline)
                        .padding(12)
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                Text(book?.title ?? "")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer()
            HStack {
                Button {
                    showTOC = true
                } label: {
                    Label("目录", systemImage: "list.bullet")
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .glassEffect(.regular.interactive(), in: .capsule)
                }
                Spacer()
                Text("第 \(spineIndex + 1)/\(book?.spine.count ?? 1) 节 · \(page + 1)/\(pageCount) 页")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .transition(.opacity)
    }

    private var tocSheet: some View {
        NavigationStack {
            List(book?.toc ?? []) { item in
                Button {
                    jump(to: item)
                } label: {
                    HStack {
                        Text(item.title)
                            .foregroundStyle(.primary)
                            .padding(.leading, CGFloat(item.level) * 16)
                        Spacer()
                        if let book, book.spine.indices.contains(spineIndex),
                           item.href.components(separatedBy: "#").first == book.spine[spineIndex] {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.blue)
                        }
                    }
                }
            }
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private func handleTap(_ zone: TapZone) {
        switch zone {
        case .left:
            previousPage()
        case .right:
            nextPage()
        case .center:
            withAnimation(.easeInOut(duration: 0.2)) { showChrome.toggle() }
        }
    }

    private func nextPage() {
        guard let book else { return }
        if page < pageCount - 1 {
            page += 1
            NotificationCenter.default.post(name: .readerGoToPage, object: page)
            saveProgress()
        } else if spineIndex < book.spine.count - 1 {
            openChapter(spineIndex + 1, page: 0)
        }
    }

    private func previousPage() {
        if page > 0 {
            page -= 1
            NotificationCenter.default.post(name: .readerGoToPage, object: page)
            saveProgress()
        } else if spineIndex > 0 {
            openChapter(spineIndex - 1, page: -1)
        }
    }

    private func openChapter(_ index: Int, page targetPage: Int) {
        fragment = nil
        initialPage = targetPage
        page = max(0, targetPage)
        spineIndex = index
    }

    private func jump(to item: TOCItem) {
        guard let book else { return }
        let pieces = item.href.components(separatedBy: "#")
        guard let index = book.spine.firstIndex(of: pieces[0]) else { return }
        showTOC = false
        fragment = pieces.count > 1 ? pieces[1] : nil
        initialPage = 0
        page = 0
        if index == spineIndex {
            // 同章跳转需要强制重载
            spineIndex = index
            NotificationCenter.default.post(name: .readerReload, object: fragment)
        } else {
            spineIndex = index
        }
    }

    private func saveProgress() {
        store.updateProgress(bookID: bookID, spineIndex: spineIndex,
                             page: page, pageCount: pageCount)
    }
}

enum TapZone {
    case left, center, right
}

extension Notification.Name {
    static let readerGoToPage = Notification.Name("readerGoToPage")
    static let readerReload = Notification.Name("readerReload")
}

// MARK: - WKWebView 包装

struct WebReader: UIViewRepresentable {
    var fileURL: URL
    var rootURL: URL
    var initialPage: Int
    var fragment: String?
    var onReady: (Int, Int) -> Void
    var onPageChange: (Int) -> Void
    var onTap: (TapZone) -> Void
    var onOpenChapter: (Int) -> Void
    var spine: [String]

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "reader")
        config.userContentController = controller
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .white
        webView.scrollView.backgroundColor = .white
        webView.scrollView.isPagingEnabled = true
        webView.scrollView.bounces = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        context.coordinator.webView = webView
        context.coordinator.observeCommands()
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.loadedPath != fileURL.path {
            context.coordinator.loadedPath = fileURL.path
            context.coordinator.load(fileURL: fileURL, rootURL: rootURL,
                                     initialPage: initialPage, fragment: fragment)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var parent: WebReader
        weak var webView: WKWebView?
        var loadedPath: String?
        private var observers: [NSObjectProtocol] = []

        init(parent: WebReader) {
            self.parent = parent
        }

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }

        func observeCommands() {
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: .readerGoToPage, object: nil, queue: .main) { [weak self] note in
                guard let page = note.object as? Int else { return }
                self?.webView?.evaluateJavaScript("window.__goTo && window.__goTo(\(page))")
            })
            observers.append(center.addObserver(forName: .readerReload, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                self.load(fileURL: self.parent.fileURL, rootURL: self.parent.rootURL,
                          initialPage: 0, fragment: note.object as? String)
            })
        }

        func load(fileURL: URL, rootURL: URL, initialPage: Int, fragment: String?) {
            guard let webView else { return }
            // 内置宋体/楷体复制到书目录，供网页 @font-face 引用
            let fontDir = rootURL.appendingPathComponent(".bookfonts")
            let fm = FileManager.default
            try? fm.createDirectory(at: fontDir, withIntermediateDirectories: true)
            for name in ["BookSong", "BookKai"] {
                let dest = fontDir.appendingPathComponent(name + ".woff2")
                if !fm.fileExists(atPath: dest.path),
                   let src = Bundle.main.url(forResource: name, withExtension: "woff2") {
                    try? fm.copyItem(at: src, to: dest)
                }
            }
            let fontDirPath = fontDir.absoluteString
            let viewportScript = WKUserScript(source: ReaderScript.viewportSource,
                                              injectionTime: .atDocumentStart, forMainFrameOnly: true)
            let script = WKUserScript(source: ReaderScript.source(initialPage: initialPage, fragment: fragment, fontDir: fontDirPath),
                                      injectionTime: .atDocumentEnd, forMainFrameOnly: true)
            webView.configuration.userContentController.removeAllUserScripts()
            webView.configuration.userContentController.addUserScript(viewportScript)
            webView.configuration.userContentController.addUserScript(script)
            webView.loadFileURL(fileURL, allowingReadAccessTo: rootURL)
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                let pages = body["pages"] as? Int ?? 1
                let page = body["page"] as? Int ?? 0
                parent.onReady(pages, page)
            case "page":
                parent.onPageChange(body["page"] as? Int ?? 0)
            case "tap":
                switch body["zone"] as? String {
                case "left": parent.onTap(.left)
                case "right": parent.onTap(.right)
                default: parent.onTap(.center)
                }
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.navigationType == .linkActivated,
                  let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            // 书内链接：找到对应章节则交给 SwiftUI 切换，其余拦截
            let rootPath = parent.rootURL.path
            if url.isFileURL, url.path.hasPrefix(rootPath) {
                let relative = String(url.path.dropFirst(rootPath.count + 1))
                if let index = parent.spine.firstIndex(of: relative) {
                    parent.onOpenChapter(index)
                }
            }
            decisionHandler(.cancel)
        }
    }
}

// MARK: - 注入脚本：分页 + 字体映射 + 点按

enum ReaderScript {
    static let viewportSource = """
    (function() {
      function fix() {
        var metas = document.querySelectorAll('meta[name=viewport]');
        var meta = metas.length ? metas[0] : document.createElement('meta');
        meta.setAttribute('name', 'viewport');
        meta.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no');
        if (!metas.length && document.head) document.head.appendChild(meta);
        for (var i = 1; i < metas.length; i++) metas[i].remove();
      }
      fix();
      document.addEventListener('DOMContentLoaded', fix);
    })();
    """

    static func source(initialPage: Int, fragment: String?, fontDir: String) -> String {
        let fragmentJS = fragment.map { "'\($0.replacingOccurrences(of: "'", with: "\\'"))'" } ?? "null"
        return """
        (function() {
          var style = document.createElement('style');
          style.textContent = `
            @font-face { font-family: 'BookSong'; src: url('\(fontDir)BookSong.woff2') format('woff2'); }
            @font-face { font-family: 'BookKai'; src: url('\(fontDir)BookKai.woff2') format('woff2'); }
            @font-face { font-family: 'DK-SONGTI'; src: local('STSongti-SC-Regular'), local('Songti SC'); }
            @font-face { font-family: 'DK-SONG'; src: local('STSongti-SC-Regular'), local('Songti SC'); }
            @font-face { font-family: 'STSong'; src: local('STSongti-SC-Regular'), local('Songti SC'); }
            @font-face { font-family: 'SimSun'; src: local('STSongti-SC-Regular'), local('Songti SC'); }
            @font-face { font-family: 'DK-KAITI'; src: local('STKaitiSC-Regular'), local('Kaiti SC'); }
            @font-face { font-family: 'KaiTi'; src: local('STKaitiSC-Regular'), local('Kaiti SC'); }
            @font-face { font-family: 'STKaiti'; src: local('STKaitiSC-Regular'), local('Kaiti SC'); }
            @font-face { font-family: 'DK-HEITI'; src: local('PingFang SC'); }
            @font-face { font-family: 'SimHei'; src: local('PingFang SC'); }
            @font-face { font-family: 'DK-FANGSONG'; src: local('STFangsong'), local('STSongti-SC-Regular'), local('Songti SC'); }
            @font-face { font-family: 'zw'; src: local('STSongti-SC-Regular'), local('Songti SC'), local('STSong'); }
            @font-face { font-family: 'st'; src: local('STSongti-SC-Regular'), local('Songti SC'), local('STSong'); }
            @font-face { font-family: '宋体'; src: local('STSongti-SC-Regular'), local('Songti SC'), local('STSong'); }
            @font-face { font-family: 'kt'; src: local('STKaitiSC-Regular'), local('Kaiti SC'), local('STKaiti'); }
            @font-face { font-family: '楷体'; src: local('STKaitiSC-Regular'), local('Kaiti SC'), local('STKaiti'); }
            @font-face { font-family: 'fs'; src: local('STFangsong'), local('STSongti-SC-Regular'), local('Songti SC'); }
            @font-face { font-family: 'fangsong'; src: local('STFangsong'), local('STSongti-SC-Regular'), local('Songti SC'); }
            @font-face { font-family: '仿宋'; src: local('STFangsong'), local('STSongti-SC-Regular'), local('Songti SC'); }
            @font-face { font-family: 'xihei'; src: local('PingFang SC'); }
            @font-face { font-family: '细黑体'; src: local('PingFang SC'); }
            @font-face { font-family: 'DK-XIHEITI'; src: local('PingFang SC'); }
            @font-face { font-family: 'DK-XIAOBIAOSONG'; src: local('STSongti-SC-Regular'), local('Songti SC'), local('STSong'); }
            @font-face { font-family: 'FangSong'; src: local('STFangsong'), local('STSongti-SC-Regular'), local('Songti SC'); }
            html { height: 100%; }
            body {
              height: 100vh !important;
              box-sizing: border-box !important;
              margin: 0 !important;
              padding: 44px 22px 36px 22px !important;
              color: #333;
              line-height: 1.7;
              column-width: calc(100vw - 44px) !important;
              column-gap: 44px !important;
              column-fill: auto !important;
              -webkit-text-size-adjust: 100%;
            }
            :where(body) { font-family: 'Songti SC', serif; line-height: 1.75; }
            img, svg, video {
              max-width: 100% !important;
              max-height: calc(100vh - 110px) !important;
              object-fit: contain;
              break-inside: avoid;
            }
            table { max-width: 100% !important; break-inside: avoid; }
            pre { white-space: pre-wrap !important; word-break: break-all; }
            p { orphans: 2; widows: 2; margin-top: 0; margin-bottom: 0.4em; }
            html { font-size: 13.8px; -webkit-text-size-adjust: 100%; }
            .duokan-bleed, [class*="bleed"] {
              margin-left: -22px !important;
              margin-right: -22px !important;
              width: calc(100% + 44px) !important;
              max-width: none !important;
              break-inside: avoid;
            }
            .duokan-bleed img, [class*="bleed"] img { width: 100% !important; }
          `;
          document.head.appendChild(style);

          var initialPage = \(initialPage);
          var fragment = \(fragmentJS);
          window.__pages = 1;
          window.__goTo = function(p) {
            p = Math.max(0, Math.min(p, window.__pages - 1));
            window.scrollTo(p * window.innerWidth, 0);
          };

          function post(msg) {
            window.webkit.messageHandlers.reader.postMessage(msg);
          }

          function remapFonts() {
            var map = {
              'zw': "'BookSong', serif",
              'st': "'BookSong', serif",
              'dk-songti': "'BookSong', serif",
              'dk-song': "'BookSong', serif",
              'simsun': "'BookSong', serif",
              '宋体': "'BookSong', serif",
              'dk-xiaobiaosong': "'BookSong', serif",
              'kt': "'BookKai', serif",
              'dk-kaiti': "'BookKai', serif",
              'kaiti': "'BookKai', serif",
              '楷体': "'BookKai', serif",
              'fs': "'BookSong', serif",
              'fangsong': "'BookSong', serif",
              'dk-fangsong': "'BookSong', serif",
              '仿宋': "'BookSong', serif",
              'xihei': "'PingFang SC', sans-serif",
              'dk-xiheiti': "'PingFang SC', sans-serif",
              '细黑体': "'PingFang SC', sans-serif"
            };
            var els = document.querySelectorAll('body *');
            for (var i = 0; i < els.length; i++) {
              var el = els[i];
              var fam = getComputedStyle(el).fontFamily || '';
              var first = fam.split(',')[0].trim().replace(/["']/g, '').toLowerCase();
              if (map[first]) el.style.fontFamily = map[first];
            }
          }
          remapFonts();

          function setup() {
            var w = window.innerWidth;
            var total = Math.max(document.documentElement.scrollWidth, document.body.scrollWidth);
            window.__pages = Math.max(1, Math.round(total / w));
            var target = initialPage;
            if (fragment) {
              var el = document.getElementById(fragment) || document.querySelector('[name="' + fragment + '"]');
              if (el) target = Math.floor(el.offsetLeft / w);
            }
            if (target < 0) target = window.__pages - 1;
            target = Math.max(0, Math.min(target, window.__pages - 1));
            window.scrollTo(target * w, 0);
            post({type: 'ready', pages: window.__pages, page: target});
          }

          var imagePromises = Array.prototype.map.call(document.images, function(img) {
            if (img.complete) return Promise.resolve();
            return new Promise(function(resolve) {
              img.addEventListener('load', resolve);
              img.addEventListener('error', resolve);
              setTimeout(resolve, 1500);
            });
          });
          var fontsReady = (document.fonts && document.fonts.ready) ? document.fonts.ready : Promise.resolve();
          Promise.race([
            Promise.all([fontsReady].concat(imagePromises)),
            new Promise(function(resolve) { setTimeout(resolve, 2500); })
          ]).then(function() {
            requestAnimationFrame(function() { requestAnimationFrame(setup); });
          });

          var scrollTimer = null;
          window.addEventListener('scroll', function() {
            if (scrollTimer) clearTimeout(scrollTimer);
            scrollTimer = setTimeout(function() {
              var p = Math.round(window.scrollX / window.innerWidth);
              post({type: 'page', page: Math.max(0, Math.min(p, window.__pages - 1))});
            }, 120);
          }, {passive: true});

          document.addEventListener('click', function(e) {
            var sel = window.getSelection();
            if (sel && sel.toString().length > 0) return;
            if (e.target.closest && e.target.closest('a')) return;
            var ratio = e.clientX / window.innerWidth;
            var zone = ratio < 0.3 ? 'left' : (ratio > 0.7 ? 'right' : 'center');
            post({type: 'tap', zone: zone});
          });
        })();
        """
    }
}
