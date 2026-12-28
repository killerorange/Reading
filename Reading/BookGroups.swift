import Foundation

struct BookGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var createdAt = Date()
}

/// 分组清单存取（成员关系在 Book.groupID，一本书只在一个分组）
enum BookGroupStore {
    private static let key = "bookGroups"

    static func load() -> [BookGroup] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let groups = try? JSONDecoder().decode([BookGroup].self, from: data)
        else { return [] }
        return groups
    }

    static func save(_ groups: [BookGroup]) {
        if let data = try? JSONEncoder().encode(groups) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
