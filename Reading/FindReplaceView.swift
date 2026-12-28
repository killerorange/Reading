import SwiftUI

/// 全书查找替换：先预览命中，确认后批量改（自动备份，可还原）
struct FindReplaceView: View {
    let book: Book
    let extracted: URL
    @Environment(\.dismiss) private var dismiss
    @State private var find = ""
    @State private var replacement = ""
    @State private var hits: [BookEditor.Hit] = []
    @State private var searched = false
    @State private var busy = false
    @State private var message: String?

    init(book: Book, extracted: URL) {
        self.book = book
        self.extracted = extracted
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("查找") {
                    TextField("要找的文字（广告语/错字）", text: $find)
                }
                Section("替换为（留空 = 删除）") {
                    TextField("替换成的文字", text: $replacement)
                }
                Section {
                    Button("预览命中") { search() }
                        .disabled(find.isEmpty || busy)
                    if searched {
                        if hits.isEmpty {
                            Text("没有找到").foregroundStyle(.secondary)
                        } else {
                            Text("共 \(hits.reduce(0) { $0 + $1.count }) 处，分布在 \(hits.count) 个章节文件")
                                .font(.subheadline)
                            ForEach(hits.prefix(20)) { hit in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(hit.file) · \(hit.count) 处").font(.caption).foregroundStyle(.secondary)
                                    if !hit.context.isEmpty { Text(hit.context).font(.footnote) }
                                }
                            }
                            Button(replacement.isEmpty ? "全部删除" : "全部替换", role: .destructive) { apply() }
                                .disabled(busy)
                        }
                    }
                } footer: {
                    Text("只改正文文字，不碰图片和排版标记。修改前自动备份原文件，书架长按可「还原编辑」。")
                }
            }
            .navigationTitle("查找替换")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .alert("查找替换", isPresented: Binding(get: { message != nil },
                                                  set: { if !$0 { message = nil } })) {
                Button("好", role: .cancel) { dismiss() }
            } message: { Text(message ?? "") }
        }
    }

    private func search() {
        busy = true
        let root = extracted, needle = find
        Task {
            hits = await Task.detached(priority: .userInitiated) {
                BookEditor.preview(extracted: root, find: needle)
            }.value
            searched = true
            busy = false
        }
    }

    private func apply() {
        busy = true
        let root = extracted, needle = find, value = replacement
        Task {
            let total = await Task.detached(priority: .userInitiated) {
                BookEditor.replaceAll(extracted: root, find: needle, with: value)
            }.value
            busy = false
            message = "已修改 \(total) 处"
        }
    }
}
