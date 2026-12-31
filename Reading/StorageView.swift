import SwiftUI

/// 存储管理：总占用/书籍/备份/本地数据，每本书占用，可清编辑备份
struct StorageView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var sizes: [String: Int64] = [:]
    @State private var confirmClearBackups = false

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var body: some View {
        List {
            Section("总览") {
                row("总占用", format(total))
                row("书籍文件", format(sizes["books"] ?? 0))
                row("编辑备份", format(sizes["backups"] ?? 0))
                row("本地数据", format(sizes["data"] ?? 0))
                    if (sizes["orphan"] ?? 0) > 0 {
                        row("可清理的残留文件", format(sizes["orphan"] ?? 0))
                    }
            }
            Section("每本书") {
                ForEach(store.books) { book in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.title).lineLimit(1)
                            if !book.author.isEmpty {
                                Text(book.author).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(format(sizes[book.id.uuidString] ?? 0))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button(role: .destructive) { clearOrphans() } label: {
                    Label("清理残留文件（\(format(sizes["orphan"] ?? 0))）", systemImage: "trash")
                }
                .disabled((sizes["orphan"] ?? 0) == 0)
                Button(role: .destructive) {
                    confirmClearBackups = true
                } label: {
                    Label("清空编辑备份", systemImage: "trash")
                }
                .disabled((sizes["backups"] ?? 0) == 0)
            } header: {
                Text("清理")
            } footer: {
                Text("编辑备份是查找替换/选字编辑前的自动备份，清空后不能再还原编辑。书籍和笔记不受影响。")
            }
        }
        .navigationTitle("存储管理")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: measure)
        .confirmationDialog("清空编辑备份？", isPresented: $confirmClearBackups,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) { clearBackups() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清空后不能再还原编辑，书籍和笔记不受影响。")
        }
    }

    private var total: Int64 { (sizes["books"] ?? 0) + (sizes["data"] ?? 0) }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var sum: Int64 = 0
        for case let file as URL in enumerator {
            sum += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return sum
    }

    private func measure() {
        var result: [String: Int64] = [:]
        let booksDir = documents.appendingPathComponent("Books")
        result["books"] = directorySize(booksDir)
        let registered = Set(store.books.map { $0.id.uuidString })
        var orphan: Int64 = 0
        for child in (try? FileManager.default.contentsOfDirectory(at: booksDir, includingPropertiesForKeys: nil)) ?? []
        where !registered.contains(child.lastPathComponent) {
            orphan += directorySize(child)
        }
        // 已有书籍的原始 EPUB 副本也算可清理
        for book in store.books {
            let epub = booksDir.appendingPathComponent(book.id.uuidString).appendingPathComponent("book.epub")
            orphan += Int64((try? epub.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        result["orphan"] = orphan
        var backups: Int64 = 0
        for book in store.books {
            let dir = booksDir.appendingPathComponent(book.id.uuidString)
            result[book.id.uuidString] = directorySize(dir)
            backups += directorySize(dir.appendingPathComponent("backups"))
        }
        result["backups"] = backups
        let dataFiles = ["books.json", "annotations.json", "reading-stats.json", "avatar.jpg"]
        result["data"] = dataFiles.reduce(0) { sum, name in
            let url = documents.appendingPathComponent(name)
            return sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        sizes = result
    }

    private func clearOrphans() {
        let booksDir = documents.appendingPathComponent("Books")
        let registered = Set(store.books.map { $0.id.uuidString })
        for child in (try? FileManager.default.contentsOfDirectory(at: booksDir, includingPropertiesForKeys: nil)) ?? []
        where !registered.contains(child.lastPathComponent) {
            try? FileManager.default.removeItem(at: child)
        }
        for book in store.books {
            let epub = booksDir.appendingPathComponent(book.id.uuidString).appendingPathComponent("book.epub")
            try? FileManager.default.removeItem(at: epub)
        }
        measure()
    }

    private func clearBackups() {
        let booksDir = documents.appendingPathComponent("Books")
        for book in store.books {
            let dir = booksDir.appendingPathComponent(book.id.uuidString)
                .appendingPathComponent("backups")
            try? FileManager.default.removeItem(at: dir)
        }
        measure()
    }
}
