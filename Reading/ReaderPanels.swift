import SwiftUI
import UIKit

struct ThemePanel: View {
    @Binding var zoom: Double
    @State private var draft = 1.0
    @State private var brightness = 0.5
    @State private var screen: UIScreen?

    init(zoom: Binding<Double>) { _zoom = zoom }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("缩放")
                Slider(value: $draft, in: 0.8...1.6, step: 0.05) { editing in
                    if !editing { zoom = draft }   // 松手后再排版
                }
                percent(draft)
            }
            HStack {
                Text("亮度")
                Slider(value: $brightness, in: 0...1)
                    .onChange(of: brightness) { _, value in screen?.brightness = CGFloat(value) }
                percent(brightness)
            }
        }
        .padding(24)
        .onAppear {
            draft = zoom
            screen = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }.first?.screen
            brightness = Double(screen?.brightness ?? 0.5)
        }
    }

    private func percent(_ value: Double) -> some View {
        Text("\(Int((value * 100).rounded()))%")
            .monospacedDigit()
            .frame(width: 52, alignment: .trailing)   // 两行定宽右对齐
    }
}

/// 「更多」子目录：功能格子，后续新功能往这里加
struct MorePanel: View {
    let openSearch: () -> Void
    let openTypography: () -> Void
    let openFont: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("更多").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 16) {
                Button(action: openSearch) {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 22))
                            .frame(width: 56, height: 56)
                            .background(Color(.secondarySystemBackground), in: Circle())
                            .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
                        Text("全文搜索").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                Button(action: openTypography) {
                    VStack(spacing: 8) {
                        Image(systemName: "textformat")
                            .font(.system(size: 22))
                            .frame(width: 56, height: 56)
                            .background(Color(.secondarySystemBackground), in: Circle())
                            .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
                        Text("排版").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                Button(action: openFont) {
                    VStack(spacing: 8) {
                        Image(systemName: "textformat.alt")
                            .font(.system(size: 22))
                            .frame(width: 56, height: 56)
                            .background(Color(.secondarySystemBackground), in: Circle())
                            .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
                        Text("字体").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemGroupedBackground))
    }
}
