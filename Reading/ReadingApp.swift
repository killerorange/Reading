import SwiftUI

@main
struct ReadingApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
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
