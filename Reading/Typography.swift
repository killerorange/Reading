import Foundation

/// 单书排版设置：nil 表示不覆盖，保持精排原样
struct TypographySettings: Codable, Equatable {
    var fontSize: Double?      // 基准字号 px，默认 13
    var lineHeight: Double?    // 行距倍数，默认 1.7
    var paraSpacing: Double?   // 段距 em，默认 0.4
    var sideMargin: Double?    // 左右边距，默认 26
    var topMargin: Double?     // 上边距，默认安全区
    var bottomMargin: Double?  // 下边距，默认安全区

    var isDefault: Bool { self == TypographySettings() }
}

/// 按书籍键存取排版设置（UserDefaults JSON）
enum TypographyStore {
    private static let key = "typography.byBook"

    static func load(bookKey: String) -> TypographySettings {
        all()[bookKey] ?? TypographySettings()
    }

    static func save(_ settings: TypographySettings, bookKey: String) {
        var settings = settings
        // 归一化：等于默认值视为不覆盖；钳制范围防异常值注入
        func norm(_ v: inout Double?, _ fallback: Double, _ range: ClosedRange<Double>) {
            guard let value = v, value.isFinite else { v = nil; return }
            let clamped = min(max(value, range.lowerBound), range.upperBound)
            v = abs(clamped - fallback) < 0.001 ? nil : clamped
        }
        norm(&settings.fontSize, 13, 11...22)
        norm(&settings.lineHeight, 1.7, 1.2...2.2)
        norm(&settings.paraSpacing, 0.4, 0...1.5)
        norm(&settings.sideMargin, 26, 8...48)
        norm(&settings.topMargin, 24, 0...64)
        norm(&settings.bottomMargin, 24, 0...64)
        var dict = all()
        if settings.isDefault { dict[bookKey] = nil } else { dict[bookKey] = settings }
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func all() -> [String: TypographySettings] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let dict = try? JSONDecoder().decode([String: TypographySettings].self, from: data)
        else { return [:] }
        return dict
    }

    static func replaceAll(_ dict: [String: TypographySettings]) {
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
