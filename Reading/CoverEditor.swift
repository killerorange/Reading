import SwiftUI
import UIKit

struct CoverEditorView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @State private var showPicker = false
    @State private var urlText = ""
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("从相册选择") { showPicker = true }
                }
                Section("图片链接") {
                    TextField("粘贴图片链接", text: $urlText)
                        .keyboardType(.URL).autocorrectionDisabled()
                    Button(busy ? "下载中…" : "用这个链接") {
                        Task { await download() }
                    }.disabled(busy || urlText.isEmpty)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("更换封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showPicker) {
                AvatarPicker(onPick: { image in
                    if let data = image.jpegData(compressionQuality: 0.85) {
                        store.setCover(bookID: book.id, imageData: data)
                        dismiss()
                    }
                }, onCancel: { showPicker = false })
                .ignoresSafeArea()
            }
        }
    }

    private func download() async {
        guard let url = URL(string: urlText.trimmingCharacters(in: .whitespaces)) else {
            message = "链接不对"; return
        }
        busy = true
        defer { busy = false }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard UIImage(data: data) != nil else { message = "链接里不是图片"; return }
            store.setCover(bookID: book.id, imageData: data)
            dismiss()
        } catch {
            message = "下载失败：\(error.localizedDescription)"
        }
    }
}
