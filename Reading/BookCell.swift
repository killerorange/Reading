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

/// 列表显示：一行一本。
struct BookRow: View {
    @EnvironmentObject private var store: LibraryStore
    let book: Book
    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let url = store.coverURL(book), let image = CoverCache.image(at: url) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(red: 0.13, green: 0.28, blue: 0.55))
                        Text(book.title).font(.caption).foregroundStyle(.white)
                            .multilineTextAlignment(.center).padding(4)
                    }
                }
            }
            .frame(width: 52, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.body.weight(.medium)).lineLimit(1)
                if !book.author.isEmpty {
                    Text(book.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(book.progressText)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}
