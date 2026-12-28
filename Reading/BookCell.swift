import SwiftUI
import UIKit

struct BookCell: View {
    @EnvironmentObject private var store: LibraryStore
    let book: Book

    init(book: Book) { self.book = book }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover
                .aspectRatio(0.72, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    Text(book.status.rawValue)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(statusColor)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background {
                            // 浅底小字：白底上叠一层淡色，任何封面上都看得清
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.white.opacity(0.9))
                                .overlay(RoundedRectangle(cornerRadius: 4).fill(statusColor.opacity(0.12)))
                        }
                        .padding(4)
                }
                .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
            Text(book.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 4) {
                if !book.author.isEmpty {
                    Text(book.author)
                        .lineLimit(1)
                }
                Spacer()
                Text(book.progressText)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var statusColor: Color {
        switch book.status {
        case .want: return .gray
        case .reading: return .blue
        case .finished: return .green
        }
    }

    @ViewBuilder
    private var cover: some View {
        if let url = store.coverURL(book),
           let image = CoverCache.image(at: url) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(red: 0.13, green: 0.28, blue: 0.55))
                Text(book.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(10)
            }
        }
    }
}

/// 书架与笔记页共用的封面缓存，避免反复读盘
@MainActor
enum CoverCache {
    static let cache = NSCache<NSURL, UIImage>()

    static func image(at url: URL) -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}
