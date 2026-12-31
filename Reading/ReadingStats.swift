import SwiftUI
import Combine

nonisolated struct DayReading: Identifiable, Sendable {
    let date: Date          // 当天 0 点
    let seconds: Int
    var id: Date { date }
}

nonisolated struct BookReading: Identifiable, Sendable {
    let bookKey: String
    let title: String
    let seconds: Int
    var id: String { bookKey }
}

/// 统计页的五个分区
nonisolated enum StatsRange: CaseIterable, Sendable {
    case day, week, month, year, all
}

/// 原始数据：日期("yyyy-MM-dd") × 书籍 → 秒。
@MainActor
final class ReadingStats: ObservableObject {
    static let shared = ReadingStats()

    nonisolated struct Storage: Codable, Sendable {
        var version = 1
        var days: [String: [String: Double]] = [:]
        var titles: [String: String] = [:]
    }

    /// 某天至少读这么久才算“阅读天”
    static let minimumDaySeconds = 60.0

    /// 界面读这份；只在落盘时更新，避免每次点按都让统计页、笔记页重算
    @Published private(set) var data = Storage()
    private var working = Storage()     // 计时实时写这份
    private let file: URL
    private var lastSaved = Date.distantPast

    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.firstWeekday = 2      // 周一开始
        return c
    }

    /// 测试注入临时文件；生产走 shared 默认路径
    init(fileURL: URL? = nil) {
        if let fileURL {
            file = fileURL
        } else {
            let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            file = folder.appendingPathComponent("reading-stats.json")
        }
        if let raw = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Storage.self, from: raw) {
            data = saved
            working = saved
        }
    }

    /// 有阅读记录的书籍键（字数/书籍数按记录口径）
    var recordedBookKeys: Set<String> {
        Set(data.days.values.flatMap { $0.keys })
    }

    func deleteBookRecord(_ bookKey: String) {
        for day in Array(working.days.keys) {
            working.days[day]?.removeValue(forKey: bookKey)
            if working.days[day]?.isEmpty == true { working.days.removeValue(forKey: day) }
        }
        working.titles.removeValue(forKey: bookKey)
        data = working
        save()
    }

    // MARK: - 写入

    /// 按实际发生时间记录；跨午夜的一段在 0 点拆开。
    func add(bookKey: String, title: String, from start: Date, to end: Date) {
        guard end > start else { return }
        var updated = working
        updated.titles[bookKey] = title
        var cursor = start
        while cursor < end {
            let dayStart = calendar.startOfDay(for: cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: dayStart) else { break }
            let stop = min(end, next)
            updated.days[key(cursor), default: [:]][bookKey, default: 0] += stop.timeIntervalSince(cursor)
            cursor = stop
        }
        working = updated
        if Date().timeIntervalSince(lastSaved) > 20 { save() }
    }

    func save() {
        lastSaved = Date()
        data = working
        try? JSONEncoder().encode(working).write(to: file, options: .atomic)
    }

    /// 备份恢复：逐日逐书取较大值，重复恢复不翻倍
    func merge(_ incoming: Storage) {
        var updated = working
        for (day, perBook) in incoming.days {
            for (bookKey, seconds) in perBook {
                updated.days[day, default: [:]][bookKey] =
                    max(updated.days[day]?[bookKey] ?? 0, seconds)
            }
        }
        for (bookKey, title) in incoming.titles where updated.titles[bookKey] == nil {
            updated.titles[bookKey] = title
        }
        working = updated
        save()
    }

    // MARK: - 读取

    /// 某个分区包含 reference 的时间段；all 从最早记录算起
    func interval(_ range: StatsRange, containing reference: Date = Date()) -> DateInterval {
        let component: Calendar.Component
        switch range {
        case .day: component = .day
        case .week: component = .weekOfYear
        case .month: component = .month
        case .year: component = .year
        case .all:
            let first = data.days.keys.min().flatMap(date) ?? calendar.startOfDay(for: reference)
            let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: reference)) ?? reference
            return DateInterval(start: min(first, end), end: end)
        }
        return calendar.dateInterval(of: component, for: reference)
            ?? DateInterval(start: reference, duration: 0)
    }

    /// 区间内逐日时长（含 0），按 [start, end) 计
    func daily(in interval: DateInterval) -> [DayReading] {
        var result: [DayReading] = []
        var day = calendar.startOfDay(for: interval.start)
        while day < interval.end {
            let total = data.days[key(day)]?.values.reduce(0, +) ?? 0
            result.append(DayReading(date: day, seconds: Int(total)))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return result
    }

    func total(in interval: DateInterval) -> Int {
        daily(in: interval).reduce(0) { $0 + $1.seconds }
    }

    /// 区间内每本书时长，从多到少
    func ranking(in interval: DateInterval) -> [BookReading] {
        var sums: [String: Double] = [:]
        for day in daily(in: interval) {
            for (book, seconds) in data.days[key(day.date)] ?? [:] { sums[book, default: 0] += seconds }
        }
        return sums
            .map { BookReading(bookKey: $0.key, title: data.titles[$0.key] ?? "未知书籍", seconds: Int($0.value)) }
            .sorted { $0.seconds > $1.seconds }
    }

    /// 某本书累计时长
    func seconds(for bookKey: String) -> Int {
        Int(data.days.values.reduce(0) { $0 + ($1[bookKey] ?? 0) })
    }

    var totalSeconds: Int {
        Int(data.days.values.reduce(0) { $0 + $1.values.reduce(0, +) })
    }

    private var readDays: [Date] {
        data.days
            .filter { $0.value.values.reduce(0, +) >= Self.minimumDaySeconds }
            .keys.sorted().compactMap(date)
    }

    var readingDayCount: Int { readDays.count }

    /// 截至今天的连续天数；今天还没读不算中断
    var currentStreak: Int {
        let set = Set(readDays.map(key))
        var day = calendar.startOfDay(for: Date())
        if !set.contains(key(day)) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        var count = 0
        while set.contains(key(day)) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    var longestStreak: Int {
        var best = 0, run = 0
        var last: Date?
        for day in readDays {
            let gap = last.flatMap { calendar.dateComponents([.day], from: $0, to: day).day }
            run = gap == 1 ? run + 1 : 1
            best = max(best, run)
            last = day
        }
        return best
    }

    func exportJSON() throws -> Data { try JSONEncoder().encode(data) }

    private func key(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
