import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        TabView {
            Tab("书架", systemImage: "books.vertical") {
                ShelfView()
            }
            Tab("笔记", systemImage: "highlighter") {
                NotesTabView()
            }
            Tab("设置", systemImage: "gearshape") {
                SettingsView()
            }
            Tab(role: .search) {
                ShelfSearchView()
            }
        }
    }
}
