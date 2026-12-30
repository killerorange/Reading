import SwiftUI

/// 阅读报告分享图（按当前统计范围生成）
struct StatsShareCard: View {
    let avatar: UIImage?
    let nickname: String
    let rangeTitle: String
    let totalText: String
    let daysText: String
    let bars: [(label: String, seconds: Int)]
    let ranking: [(title: String, text: String)]
    let footer: String

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 14) {
                Group {
                    if let avatar {
                        Image(uiImage: avatar).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Circle().fill(Color(.secondarySystemBackground))
                            Text("阅").font(.system(size: 26, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                            Circle().fill(Color.orange).frame(width: 10, height: 10)
                                .offset(x: 16, y: 16)
                        }
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(nickname)的阅读报告").font(.title3.weight(.bold))
                    Text(rangeTitle).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 8) {
                Text(totalText).font(.system(size: 36, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                Text(daysText).font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            barChart
            if !ranking.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("单书排行").font(.headline)
                    ForEach(Array(ranking.enumerated()), id: \.offset) { index, item in
                        HStack {
                            Text("\(index + 1). \(item.title)").lineLimit(1)
                            Spacer()
                            Text(item.text).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                    }
                }
            }
            if !footer.isEmpty {
                Text(footer).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(36)
        .frame(width: 450)
        .background(Color(.systemGroupedBackground))
    }

    private var barChart: some View {
        let maxSeconds = max(1, bars.map(\.seconds).max() ?? 1)
        return HStack(alignment: .bottom, spacing: bars.count > 14 ? 2 : 8) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, bar in
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(bar.seconds == maxSeconds && bar.seconds > 0
                              ? Color.accentColor : Color.accentColor.opacity(0.35))
                        .frame(height: max(6, 110 * CGFloat(bar.seconds) / CGFloat(maxSeconds)))
                    if bars.count <= 14 {
                        Text(bar.label).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.6).fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 140, alignment: .bottom)
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20))
    }
}
