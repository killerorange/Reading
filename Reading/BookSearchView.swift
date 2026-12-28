import SwiftUI

/// 全文搜索：按章分组、关键词蓝字，点结果跳到原文
struct BookSearchView: View {
    @ObservedObject var engine: ReaderEngine
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [BookSearch.Result] = []
    @State private var searched = false
    @State private var busy = false
    @FocusState private var focused: Bool

    init(engine: ReaderEngine) { self.engine = engine }

    private var groups: [(title: String, items: [BookSearch.Result])] {
        var order: [String] = []
        var map: [String: [BookSearch.Result]] = [:]
        for result in results {
            if map[result.chapterTitle] == nil { order.append(result.chapterTitle) }
            map[result.chapterTitle, default: []].append(result)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if busy {
                    ProgressView("搜索中…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if searched && results.isEmpty {
                    ContentUnavailableView("没有找到", systemImage: "magnifyingglass",
                                           description: Text("换个关键词试试"))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(groups, id: \.title) { group in
                                Text(group.title).font(.headline)
                                ForEach(group.items) { result in
                                    Button {
                                        dismiss()
                                        engine.openSearch(path: result.chapterPath, offset: result.offset, length: result.match.count)
                                    } label: {
                                        Text(attributed(result))
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(14)
                                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("全文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜索全书")
            .onSubmit(of: .search) { search() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("搜索") { search() }.disabled(query.isEmpty || busy)
                }
            }
        }
    }

    private func attributed(_ result: BookSearch.Result) -> AttributedString {
        var text = AttributedString(result.before)
        var match = AttributedString(result.match)
        match.foregroundColor = .blue
        text += match
        text += AttributedString(result.after)
        return text
    }

    private func search() {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return }
        busy = true
        let root = engine.book.rootURL
        let chapters = engine.book.spine.enumerated().map {
            (path: $0.element.path, title: engine.chapterTitle($0.offset))
        }
        Task {
            results = await Task.detached(priority: .userInitiated) {
                BookSearch.search(extracted: root, chapters: chapters, query: needle)
            }.value
            searched = true
            busy = false
        }
    }
}
