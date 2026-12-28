import SwiftUI

/// 全局外观（浅色/深色/跟随系统）。App 根视图、设置页、阅读页共用同一套判断。
enum AppAppearance {
    static let key = "app.appearance"

    /// nil 表示跟随系统
    static func colorScheme(_ value: String) -> ColorScheme? {
        value == "dark" ? .dark : value == "light" ? .light : nil
    }

    static func isDark(_ value: String, system: ColorScheme) -> Bool {
        value == "dark" || (value == "system" && system == .dark)
    }
}
