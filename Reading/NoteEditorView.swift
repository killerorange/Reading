import SwiftUI

/// 引文 + 想法输入
struct NoteEditorView: View {
    let quote: String
    var title = "笔记"
    let onSave: (String) -> Void
    var onTyping: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @FocusState private var focused: Bool

    init(quote: String, initial: String, title: String = "笔记", onTyping: @escaping () -> Void = {}, onSave: @escaping (String) -> Void) {
        self.quote = quote
        self.title = title
        self.onSave = onSave
        self.onTyping = onTyping
        _text = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView {
                    Text(quote).font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100)
                Divider()
                TextEditor(text: $text)
                    .focused($focused)
                    .onChange(of: text) { _, _ in onTyping() }
            }
            .padding()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                }
            }
            .onAppear { focused = true }
        }
    }
}
