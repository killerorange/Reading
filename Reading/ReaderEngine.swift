import SwiftUI
import WebKit
import Combine

/// 管理章节页面：预加载、分页、手势、进度。
///
/// 状态全部声明在本文件，行为按职责分在扩展里：
///   +Chapters 页面池/换章/预加载/进度   +Layout 排版与设置   +WebView 代理回调
///   +Navigation 翻页与跳转              +Gestures 点按滑动   +Marks 选字与标注
/// 扩展分文件后这些属性不能再标 private；视图层只应读 @Published 值、调 Navigation 里的方法。
@MainActor
final class ReaderEngine: NSObject, ObservableObject {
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
    @Published var loading = false
    @Published var spineIndex = 0
    @Published var page = 0
    @Published var pageCount = 1

    var zoom: Double
    var dark: Bool
    var typography = TypographySettings()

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
    var storeWatch: AnyCancellable?
    var jumpTarget: (spine: Int, anchor: TextAnchor)?
    let schemeHandler: ReaderSchemeHandler
    let world = WKContentWorld.defaultClient
    let spineByPath: [String: Int]

    var pages: [ReaderPage] = []
    var current: ReaderPage?
    var waiting: (page: ReaderPage, target: Target, needsJump: Bool)?
    var queuedTurn = 0          // 加载中收到的翻页：+1 / -1
    var turning = false
    var revision = 0
    var offset = 0
    var started = false
    var snapshot: UIView?
    var spinnerTask: Task<Void, Never>?
    var preloadTask: Task<Void, Never>?
    let restored: ReadingPosition?

    init(book: EPUBBook, progressKey: String? = nil, jump: NoteLocation? = nil, zoom: Double, dark: Bool) {
        self.book = book
        self.progressKey = progressKey ?? book.key
        self.zoom = zoom
        self.dark = dark
        self.typography = TypographyStore.load(bookKey: progressKey ?? book.key)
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

    func dismissOverlay() {
        stopEdgeTurning()
        selecting = false
        pendingSelection = nil
        overlay.dismiss()
    }
}
