import SwiftUI

/// 图片全屏查看：双指缩放、拖动，底部图题与分享（可存相册）
struct ImagePreviewView: View {
    let preview: ReaderEngine.ImagePreview
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    init(preview: ReaderEngine.ImagePreview) { self.preview = preview }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image = UIImage(data: preview.data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(MagnificationGesture()
                        .onChanged { scale = min(6, max(1, lastScale * $0)) }
                        .onEnded { _ in lastScale = scale; if scale == 1 { offset = .zero; lastOffset = .zero } })
                    .simultaneousGesture(DragGesture()
                        .onChanged { if scale > 1 { offset = CGSize(width: lastOffset.width + $0.translation.width,
                                                                    height: lastOffset.height + $0.translation.height) } }
                        .onEnded { _ in lastOffset = offset })
                    .onTapGesture(count: 2) {
                        withAnimation { scale = scale > 1 ? 1 : 2.5; lastScale = scale; offset = .zero; lastOffset = .zero }
                    }
            }
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                }
                Spacer()
                HStack(alignment: .bottom) {
                    if !preview.caption.isEmpty {
                        Text(preview.caption).font(.footnote).foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    if let image = UIImage(data: preview.data) {
                        ShareLink(item: Image(uiImage: image),
                                  preview: SharePreview(preview.caption.isEmpty ? "图片" : preview.caption,
                                                        image: Image(uiImage: image))) {
                            Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        }
                        .glassEffect(.regular.interactive(), in: .circle)
                    }
                }
            }
            .padding(.horizontal, 16)
            .foregroundStyle(.white)
        }
        .statusBarHidden()
    }
}
