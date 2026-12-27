import Foundation

nonisolated struct ReadingPosition: Codable, Sendable {
    var spineIndex: Int
    var page: Int
    var pageCount: Int
    var offset: Int      // 当前页首字符在本章的偏移，缩放后靠它定位
}

/// 解压缓存与阅读进度。
nonisolated enum BookStore {
    /// 传入 .epub 文件或已解压目录。耗时操作，请在后台调用。
    static func open(_ url: URL, key overrideKey: String? = nil) throws -> EPUBBook {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw EPUBError.missing(url.lastPathComponent)
        }
        if isDirectory.boolValue {
            return try EPUBParser.parse(root: url, key: overrideKey ?? url.lastPathComponent)
        }
        let size = (try fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let key = overrideKey ?? "\(url.lastPathComponent)-\(size)"
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EPUBReader", isDirectory: true)
        let folder = base.appendingPathComponent(key, isDirectory: true)

        if !fm.fileExists(atPath: folder.path) {
            // 先解压到临时目录，成功后改名，避免半成品被当成缓存
            let temp = base.appendingPathComponent("tmp-\(UUID().uuidString)", isDirectory: true)
            do {
                try ZipArchive.extract(url, to: temp)
                try fm.moveItem(at: temp, to: folder)
            } catch {
                try? fm.removeItem(at: temp)
                if !fm.fileExists(atPath: folder.path) { throw error }
            }
        }
        return try EPUBParser.parse(root: folder, key: key)
    }

    static func position(for key: String) -> ReadingPosition? {
        guard let data = UserDefaults.standard.data(forKey: "epub.pos." + key) else { return nil }
        return try? JSONDecoder().decode(ReadingPosition.self, from: data)
    }

    static func save(_ position: ReadingPosition, for key: String) {
        if let data = try? JSONEncoder().encode(position) {
            UserDefaults.standard.set(data, forKey: "epub.pos." + key)
        }
    }
}
