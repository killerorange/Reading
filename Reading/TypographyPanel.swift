import SwiftUI

/// 排版面板：只对当前书生效，未动的项保持精排原样
struct TypographyPanel: View {
    @ObservedObject var engine: ReaderEngine
    @Binding var zoom: Double
    @State private var draft = TypographySettings()
    @State private var tab = "字体"

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("阅读设置").font(.headline)
                Spacer()
                Button("恢复默认") {
                    draft = TypographySettings()
                    engine.setTypography(draft)
                }
                .font(.subheadline)
                .disabled(draft.isDefault)
            }
            Picker("", selection: $tab) {
                Text("字体").tag("字体")
                Text("主题").tag("主题")
                Text("排版").tag("排版")
            }
            .pickerStyle(.segmented)
            .onChange(of: tab) { _, _ in }
            Group {
            if tab == "字体" {
                FontSection { engine.reloadFont() }
            } else if tab == "主题" {
                ThemePanel(zoom: $zoom)
            } else {
            row("字号", value: $draft.fontSize, range: 11...22, step: 0.5, fallback: 13, format: "%.1f")
            row("行距", value: $draft.lineHeight, range: 1.2...2.2, step: 0.05, fallback: 1.7, format: "%.2f")
            row("段距", value: $draft.paraSpacing, range: 0...1.5, step: 0.1, fallback: 0.4, format: "%.1f")
            row("左右边距", value: $draft.sideMargin, range: 8...48, step: 2, fallback: 26, format: "%.0f")
            row("上边距", value: $draft.topMargin, range: 0...64, step: 2, fallback: 24, format: "%.0f")
            row("下边距", value: $draft.bottomMargin, range: 0...64, step: 2, fallback: 24, format: "%.0f")
            Text("只对本书生效，未调节的项保持精排原样")
                .font(.caption).foregroundStyle(.secondary)
            }
            }
            .id(tab)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transaction { $0.animation = nil }
        }
        .padding(20)
        .onAppear { draft = engine.typography }
    }

    private func row(_ title: String, value: Binding<Double?>, range: ClosedRange<Double>,
                     step: Double, fallback: Double, format: String) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 72, alignment: .leading)
            Slider(value: Binding(get: { value.wrappedValue ?? fallback },
                                  set: { value.wrappedValue = $0 }),
                   in: range, step: step) { editing in
                if !editing { engine.setTypography(draft) }   // 松手后再排版
            }
            Text(value.wrappedValue.map { String(format: format, $0) } ?? "默认")
                .monospacedDigit().frame(width: 52, alignment: .trailing)
                .foregroundStyle(value.wrappedValue == nil ? .secondary : .primary)
            Button {
                value.wrappedValue = nil
                engine.setTypography(draft)
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .disabled(value.wrappedValue == nil)
        }
    }
}
