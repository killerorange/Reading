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
    @State private var picked: UIImage?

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
            .fullScreenCover(item: Binding(get: { picked.map { PickedImage(image: $0) } },
                                           set: { picked = $0?.image })) { item in
                CoverCropView(image: item.image) { cropped in
                    if let data = cropped.jpegData(compressionQuality: 0.85) {
                        store.setCover(bookID: book.id, imageData: data)
                    }
                    picked = nil
                    dismiss()
                } onCancel: { picked = nil }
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
                    picked = image
                    showPicker = false
                }, onCancel: { showPicker = false }, allowsEditing: false)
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

struct PickedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// 竖长方形封面裁剪：拖动+双指缩放，框里看到的就是封面。
struct CoverCropView: View {
    let image: UIImage
    let onDone: (UIImage) -> Void
    let onCancel: () -> Void
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let frameW = min(geo.size.width - 48, (geo.size.height - 180) * 0.72)
            let frameH = frameW / 0.72
            let base = max(frameW / image.size.width, frameH / image.size.height)
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .frame(width: image.size.width * base * scale,
                           height: image.size.height * base * scale)
                    .offset(offset)
                    .gesture(DragGesture()
                        .onChanged { offset = CGSize(width: lastOffset.width + $0.translation.width,
                                                     height: lastOffset.height + $0.translation.height) }
                        .onEnded { _ in lastOffset = offset })
                    .gesture(MagnificationGesture()
                        .onChanged { scale = max(1, lastScale * $0) }
                        .onEnded { _ in lastScale = scale })
                Rectangle()
                    .stroke(Color.white, lineWidth: 2)
                    .frame(width: frameW, height: frameH)
                    .allowsHitTesting(false)
                VStack {
                    Spacer()
                    HStack {
                        Button("取消") { onCancel() }.foregroundStyle(.white)
                        Spacer()
                        Button("选取") { onDone(crop(frameW: frameW, frameH: frameH, base: base)) }
                            .foregroundStyle(.white).bold()
                    }.padding(24)
                }
            }
        }
    }

    private func crop(frameW: CGFloat, frameH: CGFloat, base: CGFloat) -> UIImage {
        let total = base * scale
        let cropW = frameW / total
        let cropH = frameH / total
        let centerX = image.size.width / 2 - offset.width / total
        let centerY = image.size.height / 2 - offset.height / total
        let x = min(max(centerX - cropW / 2, 0), max(image.size.width - cropW, 0))
        let y = min(max(centerY - cropH / 2, 0), max(image.size.height - cropH, 0))
        guard let cg = image.cgImage else { return image }
        let px = image.scale
        let rect = CGRect(x: x * px, y: y * px, width: cropW * px, height: cropH * px)
        guard let cropped = cg.cropping(to: rect) else { return image }
        return UIImage(cgImage: cropped, scale: px, orientation: image.imageOrientation)
    }
}
