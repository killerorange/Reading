import SwiftUI

struct SettingsView: View {
    @AppStorage(AppAppearance.key) private var appearance = "system"
    var body: some View {
        NavigationStack {
            List {
                Section("阅读") {
                    Picker("外观", selection: $appearance) {
                        Text("浅色").tag("light")
                        Text("深色").tag("dark")
                        Text("跟随系统").tag("system")
                    }
                    LabeledContent("整体缩放", value: "阅读页主题面板")
                }
                Section("关于") {
                    LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-")
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top) {
                PageHeader(title: "设置")
            }
        }
    }
}
