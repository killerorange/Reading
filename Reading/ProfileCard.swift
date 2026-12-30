import SwiftUI
import PhotosUI

/// 设置页个人资料卡：头像/昵称/签名可改，下方数据卡片点进阅读统计
struct ProfileCard: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject private var stats = ReadingStats.shared
    @AppStorage("profile.name") private var name = "小橘"
    @AppStorage("profile.signature") private var signature = "让阅读回到你喜欢的样子"
    @State private var avatarItem: PhotosPickerItem?
    @State private var avatar: UIImage?
    @State private var editingName = false
    @State private var editingSignature = false
    @State private var draft = ""

    private var avatarURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("avatar.jpg")
    }

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 16) {
                PhotosPicker(selection: $avatarItem, matching: .images) {
                    Group {
                        if let avatar {
                            Image(uiImage: avatar).resizable().scaledToFill()
                        } else {
                            ZStack {
                                Circle().fill(Color(.secondarySystemBackground))
                                Text("阅").font(.system(size: 34, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                                Circle().fill(Color.orange)
                                    .frame(width: 14, height: 14)
                                    .offset(x: 22, y: 22)
                            }
                        }
                    }
                    .frame(width: 84, height: 84)
                    .clipShape(Circle())
                }
                .buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        draft = name; editingName = true
                    } label: {
                        HStack(spacing: 6) {
                            Text(name).font(.title.weight(.bold)).foregroundStyle(.primary)
                            Image(systemName: "pencil").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    Button {
                        draft = signature; editingSignature = true
                    } label: {
                        Text(signature).font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            NavigationLink {
                StatsView()
            } label: {
                HStack(spacing: 0) {
                    statItem(value: durationValue, unit: durationUnit, label: "阅读时长")
                    divider
                    statItem(value: "\(store.books.count)", unit: "本", label: "阅读书籍")
                    divider
                    statItem(value: "\(stats.readingDayCount)", unit: "天", label: "阅读天数")
                }
                .padding(.vertical, 20)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 24))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .onAppear {
            if avatar == nil { avatar = UIImage(contentsOfFile: avatarURL.path) }
        }
        .onChange(of: avatarItem) { _, item in
            Task {
                guard let data = try? await item?.loadTransferable(type: Data.self),
                      let image = UIImage(data: data),
                      let thumb = image.preparingThumbnail(of: CGSize(width: 300, height: 300)),
                      let jpeg = thumb.jpegData(compressionQuality: 0.85) else { return }
                try? jpeg.write(to: avatarURL, options: .atomic)
                avatar = thumb
            }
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
                Text(value).font(.system(size: 34, weight: .bold)).foregroundStyle(.primary)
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

    private var durationUnit: String { stats.totalSeconds / 60 >= 600 ? "小时" : "分钟" }
}
