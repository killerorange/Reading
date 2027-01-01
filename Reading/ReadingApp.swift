import SwiftUI

@main
struct ReadingApp: App {
    @StateObject private var store: LibraryStore

    init() {
        _store = StateObject(wrappedValue: LibraryStore())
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
