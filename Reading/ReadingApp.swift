import SwiftUI

@main
struct ReadingApp: App {
    @StateObject private var store = LibraryStore()
    @AppStorage("app.appearance") private var appearance = "system"

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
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
