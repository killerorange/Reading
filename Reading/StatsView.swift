import SwiftUI

/// 阅读统计：日/周/月/年/全部分区，数据来自 ReadingStats。
struct StatsView: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var stats = ReadingStats.shared
    @State private var range: StatsRange = .week
    @State private var shareItem: ShareImageItem?
    @State private var wordText = WordCount.cachedTotalText ?? "计算中"
    @State private var selectedBar: Int?
    @State private var offset = 0
    @State private var recordToDelete: BookReading?
    @State private var showAllRanking = false
    private let ranges: [(StatsRange, String)] = [(.day, "日"), (.week, "周"), (.month, "月"),
                                                   (.year, "年"), (.all, "全部")]

    private var interval: DateInterval {
        let component: Calendar.Component? = switch range {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        case .all: nil
        }
        guard let component,
              let reference = Calendar.current.date(byAdding: component, value: offset, to: Date())
        else { return stats.interval(range) }
        return stats.interval(range, containing: reference)
    }

    private var periodLabel: String {
        let f = DateFormatter()
        switch range {
        case .day: f.dateFormat = "M月d日"
        case .week: f.dateFormat = "M月d日起一周"
        case .month: f.dateFormat = "yyyy年M月"
        case .year: f.dateFormat = "yyyy年"
        case .all: return "全部"
        }
        return f.string(from: interval.start)
    }
    private var total: Int { stats.total(in: interval) }
    private var ranking: [BookReading] {
        stats.ranking(in: interval).map { item in
            guard let book = store.books.first(where: { $0.id.uuidString == item.bookKey }) else { return item }
            return BookReading(bookKey: item.bookKey, title: book.title, seconds: item.seconds)
        }
    }

    /// 柱状图数据：日/周/月按天，年按月，全部按年。
    private var bars: [(label: String, seconds: Int)] {
        let daily = stats.daily(in: interval)
        switch range {
        case .day, .week, .month:
            let f = DateFormatter(); f.dateFormat = range == .month ? "d" : "E"
            return daily.map { (f.string(from: $0.date), $0.seconds) }
        case .year:
            let f = DateFormatter(); f.dateFormat = "M月"
            var sums: [Int: Int] = [:]
            for d in daily { sums[Calendar.current.component(.month, from: d.date), default: 0] += d.seconds }
            return (1...12).map { ("\($0)月", sums[$0] ?? 0) }
        case .all:
            var sums: [Int: Int] = [:]
            for d in daily { sums[Calendar.current.component(.year, from: d.date), default: 0] += d.seconds }
            return sums.keys.sorted().map { ("\($0)", sums[$0] ?? 0) }
        }
    }

    var body: some View {
            ScrollView {
                VStack(spacing: 20) {
                    Picker("统计范围", selection: $range) {
                        ForEach(ranges, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: range) { _, _ in offset = 0 }

                    if range != .all {
                        HStack {
                            Button { offset -= 1 } label: {
                                Image(systemName: "chevron.left").frame(width: 36, height: 36)
                            }
                            Spacer()
                            Text(periodLabel).font(.headline)
                            Spacer()
                            Button { offset += 1 } label: {
                                Image(systemName: "chevron.right").frame(width: 36, height: 36)
                            }
                            .disabled(offset >= 0)
                            .opacity(offset >= 0 ? 0.3 : 1)
                        }
                    }

                    HStack(spacing: 12) {
                        statCard(title: "本期时长", value: format(total))
                        statCard(title: "阅读天数", value: "\(stats.readingDayCount) 天")
                        statCard(title: "连续阅读", value: "\(stats.currentStreak) 天")
                    }
                    HStack(spacing: 12) {
                        statCard(title: "阅读字数", value: wordText)
                        statCard(title: "阅读书籍", value: "\(stats.recordedBookKeys.count) 本")
                    }

                    if bars.contains(where: { $0.seconds > 0 }) {
                        barChart
                    } else {
                        Text("这个区间还没有阅读记录")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .padding(.vertical, 24)
                    }

                    if !ranking.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("单书排行").font(.headline)
                            VStack(spacing: 0) {
                                ForEach(showAllRanking ? ranking : Array(ranking.prefix(5))) { item in
                                    SwipeDeleteRow { rankingRow(item) } onDelete: {
                                        recordToDelete = item
                                    }
                                    if item.id != (showAllRanking ? ranking : Array(ranking.prefix(5))).last?.id { Divider().padding(.leading, 94) }
                                }
                            }
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemGroupedBackground),
                                        in: RoundedRectangle(cornerRadius: 24))
                            if ranking.count > 5 {
                                Button(showAllRanking ? "收起" : "展开全部（共 \(ranking.count) 本）") {
                                    showAllRanking.toggle()
                                }
                                .font(.subheadline)
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }

                    analysisSection

                    Text("累计阅读 \(format(stats.totalSeconds)) · 最长连续 \(stats.longestStreak) 天")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(16)
                .alert("删除阅读记录", isPresented: Binding(get: { recordToDelete != nil },
                       set: { if !$0 { recordToDelete = nil } })) {
                    Button("取消", role: .cancel) { recordToDelete = nil }
                    Button("删除", role: .destructive) {
                        if let item = recordToDelete {
                            stats.deleteBookRecord(item.bookKey)
                        }
                        recordToDelete = nil
                    }
                } message: {
                    Text("将删除《\(recordToDelete?.title ?? "")》的全部阅读时长记录，删除后无法恢复。书籍本身不受影响。")
                }
            }
            .onAppear {
                let keys = stats.recordedBookKeys
                let books = store.books.filter { keys.contains($0.id.uuidString) }
                Task.detached(priority: .userInitiated) {
                    let result = WordCount.format(WordCount.totalWords(for: books))
                    await MainActor.run { wordText = result.value + " " + result.unit }
                }
            }
            .navigationTitle("阅读统计")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { share() } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("分享阅读报告")
                }
            }
            .sheet(item: $shareItem) { item in
                SharePreviewView(image: item.image)
            }
    }

    private func rankingRow(_ item: BookReading) -> some View {
        let book = store.books.first { $0.id.uuidString == item.bookKey }
        let totalAll = stats.ranking(in: stats.interval(.all))
            .first { $0.bookKey == item.bookKey }?.seconds ?? item.seconds
        return HStack(spacing: 14) {
            Group {
                if let book, let url = store.coverURL(book),
                   let image = CoverCache.image(at: url) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color(red: 0.13, green: 0.28, blue: 0.55))
                        Text(item.title).font(.caption2).foregroundStyle(.white)
                            .lineLimit(3).padding(4)
                    }
                }
            }
            .frame(width: 70, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(book?.title ?? item.title).font(.headline).lineLimit(2)
                if let author = book?.author, !author.isEmpty {
                    Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text("本期 \(format(item.seconds)) · 累计 \(format(totalAll))")
                    .font(.subheadline).foregroundStyle(.primary)
                if let last = book?.lastReadAt {
                    Text("最近阅读 \(last.formatted(.relative(presentation: .named)))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .padding(.vertical, 12)
    }

    private var analysisSection: some View {
        let days = max(1, stats.daily(in: interval).filter { $0.seconds >= 60 }.count)
        let average = total / days
        let length = interval.duration
        let previous = DateInterval(start: interval.start.addingTimeInterval(-length), duration: length)
        let previousTotal = stats.total(in: previous)
        let change: String = {
            if range == .all { return "—" }
            if previousTotal == 0 { return total > 0 ? "新高" : "—" }
            let pct = Int((Double(total - previousTotal) / Double(previousTotal) * 100).rounded())
            return pct >= 0 ? "+\(pct)%" : "\(pct)%"
        }()
        let topShare = ranking.first.map {
            total > 0 ? "\($0.title) 占 \(Int((Double($0.seconds) / Double(total) * 100).rounded()))%" : "—"
        } ?? "—"
        return VStack(alignment: .leading, spacing: 12) {
            Text("阅读分析").font(.headline)
            HStack(spacing: 12) {
                statCard(title: "日均阅读", value: format(average))
                statCard(title: "较上期", value: change)
                statCard(title: "连续阅读", value: "\(stats.currentStreak) 天")
            }
            Text("读得最久：\(topShare)")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func share() {
        let rangeName = ranges.first { $0.0 == range }?.1 ?? ""
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        let title: String
        switch range {
        case .day: title = "今日 · \(formatter.string(from: interval.start))"
        case .all: title = "全部阅读"
        default:
            let end = interval.end.addingTimeInterval(-1)
            title = "本\(rangeName) · \(formatter.string(from: interval.start)) – \(formatter.string(from: end))"
        }
        let avatarURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("avatar.jpg")
        let card = StatsShareCard(
            avatar: UIImage(contentsOfFile: avatarURL.path),
            nickname: UserDefaults.standard.string(forKey: "profile.name") ?? "小橘",
            rangeTitle: title,
            totalText: "\(format(total)) · \(wordText)",
            daysText: "阅读 \(stats.readingDayCount) 天 · 连续阅读 \(stats.currentStreak) 天",
            bars: bars,
            ranking: ranking.prefix(10).map { ($0.title, format($0.seconds)) },
            footer: "")
        let renderer = ImageRenderer(content: card)
        renderer.scale = 3
        if let image = renderer.uiImage {
            shareItem = ShareImageItem(image: image)
        }
    }

    private func statCard(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(value).font(.headline)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var barChart: some View {
        let maxSeconds = max(1, bars.map(\.seconds).max() ?? 1)
        return VStack(spacing: 6) {
            GeometryReader { geo in
                if let selectedBar, bars.indices.contains(selectedBar), !bars.isEmpty {
                    let center = geo.size.width * (CGFloat(selectedBar) + 0.5) / CGFloat(bars.count)
                    Text("\(bars[selectedBar].label) · \(format(bars[selectedBar].seconds))")
                        .font(.subheadline.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8))
                        .fixedSize()
                        .position(x: min(max(center, 70), geo.size.width - 70), y: 16)
                }
            }
            .frame(height: 36)
            HStack(alignment: .bottom, spacing: bars.count > 14 ? 2 : 6) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                    VStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(bar.seconds > 0 ? Color.accentColor : Color(.systemGray5))
                            .frame(height: max(3, 110 * CGFloat(bar.seconds) / CGFloat(maxSeconds)))
                        if bars.count <= 14 {
                            Text(bar.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6).fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { selectedBar = index }
                }
            }
            .frame(height: 140, alignment: .bottom)
        }
        .onChange(of: range) { _, _ in selectedBar = nil }
    }

    private func format(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) 秒" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) 小时" : "\(hours) 小时 \(rest) 分"
    }
}

struct ShareImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// 报告图预览：保存到相册 / 分享
struct SharePreviewView: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var saved = false
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            ScrollView {
                Image(uiImage: image)
                    .resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .padding(16)
            }
            .navigationTitle("阅读报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 12) {
                    Button {
                        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                        saved = true
                    } label: {
                        Label(saved ? "已保存" : "保存到相册", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(saved)
                    Button {
                        showShare = true
                    } label: {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(16)
                .background(.bar)
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: [image])
            }
        }
    }
}

/// 左滑露出删除按钮的行，高度随内容自适应。
struct SwipeDeleteRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    let onDelete: () -> Void
    @State private var offset: CGFloat = 0
    @State private var base: CGFloat = 0

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(role: .destructive) {
                offset = 0; base = 0
                onDelete()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "trash")
                    Text("删除记录").font(.caption)
                }
                .foregroundStyle(.white)
                .frame(width: 88)
                .frame(maxHeight: .infinity)
                .background(Color.red.opacity(offset == 0 ? 0 : 1))
            }
            content()
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))
                .offset(x: offset)
                .gesture(DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        if abs(value.translation.width) > abs(value.translation.height) {
                            offset = min(0, max(-88, base + value.translation.width))
                        }
                    }
                    .onEnded { _ in
                        offset = offset < -44 ? -88 : 0
                        base = offset
                    })
        }
        .clipped()
    }
}
