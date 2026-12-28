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
            Tab("阅读统计", systemImage: "chart.bar") {
                StatsView()
            }
            Tab("设置", systemImage: "gearshape") {
                SettingsView()
            }
        }
    }
}
