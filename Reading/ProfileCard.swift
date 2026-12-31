import SwiftUI
import UIKit

/// 设置页个人资料卡：头像/昵称/签名可改，下方数据卡片点进阅读统计
struct ProfileCard: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var stats = ReadingStats.shared
    @AppStorage("profile.name") private var name = "小橘"
    @AppStorage("profile.signature") private var signature = "让阅读回到你喜欢的样子"
    @State private var showAvatarPicker = false
    @State private var avatar: UIImage?
    @State private var editingName = false
    @State private var editingSignature = false
    @State private var draft = ""
    @State private var wordText: (value: String, unit: String) = WordCount.cachedTotalText.map { text in let p = text.split(separator: " "); return (String(p.first ?? "—"), String(p.last ?? "字")) } ?? ("—", "字")

    private var avatarURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("avatar.jpg")
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 10) {
                Button { showAvatarPicker = true } label: {
                    Group {
                        if let avatar {
                            Image(uiImage: avatar).resizable().scaledToFill()
                        } else {
                            ZStack {
                                Circle().fill(Color(.secondarySystemBackground))
                                Text("阅").font(.system(size: 40, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                                Circle().fill(Color.orange)
                                    .frame(width: 16, height: 16)
                                    .offset(x: 26, y: 26)
                            }
                        }
                    }
                    .frame(width: 100, height: 100)
                    .clipShape(Circle())
                }
                .buttonStyle(.plain)
                Button {
                    draft = name; editingName = true
                } label: {
                    HStack(spacing: 6) {
                        Text(name).font(.title.weight(.bold)).foregroundStyle(.primary)
                    }
                }
                .buttonStyle(.plain)
                Button {
                    draft = signature; editingSignature = true
                } label: {
                    Text(signature).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            ZStack {
                NavigationLink {
                    StatsView()
                } label: { EmptyView() }
                .opacity(0)

                HStack(spacing: 0) {
                    statItem(value: durationValue, unit: durationUnit, label: "阅读时长")
                    divider
                    statItem(value: "\(stats.recordedBookKeys.count)", unit: "本", label: "阅读书籍")
                    divider
                    statItem(value: "\(stats.readingDayCount)", unit: "天", label: "阅读天数")
                    divider
                    statItem(value: wordValue, unit: wordUnit, label: "阅读字数")
                }
                .padding(.vertical, 20)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 24))
            }
        }
        .padding(.top, 8)
        .onAppear {
            if avatar == nil { avatar = UIImage(contentsOfFile: avatarURL.path) }
            let keys = stats.recordedBookKeys
                let books = store.books.filter { keys.contains($0.id.uuidString) }
            Task.detached(priority: .userInitiated) {
                let result = WordCount.format(WordCount.totalWords(for: books))
                await MainActor.run { wordText = result }
            }
        }
        .sheet(isPresented: $showAvatarPicker) {
            AvatarPicker { image in
                if let jpeg = image.jpegData(compressionQuality: 0.85) {
                    try? jpeg.write(to: avatarURL, options: .atomic)
                }
                avatar = image
                showAvatarPicker = false
            } onCancel: {
                showAvatarPicker = false
            }
            .ignoresSafeArea()
        }
        .alert("昵称", isPresented: $editingName) {
            TextField("昵称", text: $draft)
            Button("保存") {
                let trimmed = draft.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { name = trimmed }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("签名", isPresented: $editingSignature) {
            TextField("签名", text: $draft)
            Button("保存") { signature = draft.trimmingCharacters(in: .whitespaces) }
            Button("取消", role: .cancel) {}
        }
    }

    private var divider: some View {
        Rectangle().fill(Color(.separator)).frame(width: 1, height: 44)
    }

    private func statItem(value: String, unit: String, label: String) -> some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 28, weight: .bold)).foregroundStyle(.primary)
                Text(unit).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(label).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var durationValue: String {
        let minutes = stats.totalSeconds / 60
        if minutes >= 600 { return String(format: "%.1f", Double(minutes) / 60) }
        return "\(minutes)"
    }

    private var wordValue: String { wordText.value }
    private var wordUnit: String { wordText.unit }

    private var durationUnit: String { stats.totalSeconds / 60 >= 600 ? "小时" : "分钟" }
}

/// 系统头像选择器：可选图并裁剪位置
struct AvatarPicker: UIViewControllerRepresentable {
    let onPick: (UIImage) -> Void
    let onCancel: () -> Void
    var allowsEditing = true

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.allowsEditing = allowsEditing
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: AvatarPicker
        init(_ parent: AvatarPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let image = (info[.editedImage] as? UIImage) ?? (info[.originalImage] as? UIImage)
            if let image {
                let thumb = image.preparingThumbnail(of: CGSize(width: 300, height: 300)) ?? image
                parent.onPick(thumb)
            } else {
                parent.onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.onCancel()
        }
    }
}
