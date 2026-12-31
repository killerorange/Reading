import SwiftUI

@main
struct ReadingApp: App {
    @StateObject private var store: LibraryStore

    init() {
        let store = LibraryStore()
        // 自动测试种子：-uiTestSeed 时塞一本示例书，验筛选胶囊与统计页
        if ProcessInfo.processInfo.arguments.contains("-uiTestSeed") {
            store.seedForUITest(Book(
                id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                title: "自动测试示例书", author: "测试作者",
                folder: "Books/seed", coverPath: nil,
                spine: ["chapter-0.xhtml"],
                toc: [TOCItem(title: "第一章", href: "chapter-0.xhtml", level: 0)],
                addedAt: Date()))
        }
        _store = StateObject(wrappedValue: store)
    }
    @AppStorage(AppAppearance.key) private var appearance = "system"

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(AppAppearance.colorScheme(appearance))
                .environmentObject(store)
                .onOpenURL { url in
                    // 从其他 App 分享 EPUB 进来
                    if url.pathExtension.lowercased() == "epub" {
                        store.importEPUB(from: url)
                    }
                }
        }
    }
}
