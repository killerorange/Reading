import SwiftUI

/// 里程碑 0 空壳：验证液态玻璃四栏界面 + 云端构建 + SideStore 安装链路。
/// 功能按《阅读器第一版清单》在后续里程碑逐个加入。
struct ContentView: View {
    var body: some View {
        TabView {
            Tab("书架", systemImage: "books.vertical") {
                ShelfPlaceholderView()
            }
            Tab("笔记", systemImage: "highlighter") {
                PlaceholderView(
                    title: "笔记",
                    systemImage: "highlighter",
                    message: "高亮和想法会出现在这里"
                )
            }
            Tab("阅读时间", systemImage: "clock") {
                PlaceholderView(
                    title: "阅读时间",
                    systemImage: "clock",
                    message: "今日与累计阅读时长会出现在这里"
                )
            }
            Tab("设置", systemImage: "gearshape") {
                SettingsPlaceholderView()
            }
        }
    }
}

private struct ShelfPlaceholderView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Image(systemName: "books.vertical")
                    .font(.system(size: 56))
                    .foregroundStyle(.secondary)
                Text("书架还是空的")
                    .font(.title3.weight(.semibold))
                Text("里程碑 1 会加入 EPUB / TXT 导入")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("导入书籍") {}
                    .font(.headline)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(true)
            }
            .padding(32)
            .navigationTitle("书架")
        }
    }
}

private struct PlaceholderView: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: systemImage)
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(32)
            .navigationTitle(title)
        }
    }
}

private struct SettingsPlaceholderView: View {
    var body: some View {
        NavigationStack {
            List {
                Section("阅读") {
                    LabeledContent("深色模式", value: "跟随阅读页")
                    LabeledContent("整体缩放", value: "100%")
                }
                Section("关于") {
                    LabeledContent("版本", value: "0.1.0（里程碑 0 空壳）")
                }
            }
            .navigationTitle("设置")
        }
    }
}

#Preview {
    ContentView()
}
