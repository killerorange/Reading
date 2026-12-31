import UIKit

/// 一本书的计时。阅读页可见且 App 活跃时计时；5 分钟无操作视为挂机。
@MainActor
final class ReadingSession: NSObject {
    static let idleLimit: TimeInterval = 5 * 60

    private let bookKey: String
    private let title: String
    private var visible = false
    private var segmentStart: Date?
    private var lastActivity = Date()
    private var ticker: Task<Void, Never>?

    init(bookKey: String, title: String) {
        self.bookKey = bookKey
        self.title = title
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(resume),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(pause),
                           name: UIApplication.willResignActiveNotification, object: nil)
    }

    func start() {
        visible = true
        resume()
    }

    func stop() {
        pause()
        visible = false
    }

    /// 翻页、点按、选字、输入时调用
    func activity() {
        flush()     // 先按旧的操作时间结算，挂机部分丢弃
        lastActivity = Date()
        if segmentStart != nil { segmentStart = lastActivity }
    }

    @objc private func resume() {
        guard visible, segmentStart == nil else { return }
        lastActivity = Date()
        segmentStart = lastActivity
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                self?.flush()
            }
        }
    }

    @objc private func pause() {
        flush()
        ReadingStats.shared.save()
        segmentStart = nil
        ticker?.cancel()
        ticker = nil
    }

    private func flush() {
        guard let start = segmentStart else { return }
        let now = Date()
        let end = min(now, lastActivity.addingTimeInterval(Self.idleLimit))
        if end > start, !PrivateBooks.contains(bookKey) { ReadingStats.shared.add(bookKey: bookKey, title: title, from: start, to: end) }
        segmentStart = now
    }
}
