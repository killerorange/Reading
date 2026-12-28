import Foundation
import Compression

/// 把解压目录重新打包成标准 EPUB（mimetype 在首位且不压缩）。
extension BookEditor {

    // MARK: - 导出 EPUB

    static func exportEPUB(extracted: URL, title: String) throws -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-") + "（已编辑）.epub"
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: destination)
        var entries: [(path: String, url: URL)] = relativeFiles(extracted)
            .filter { !$0.hasPrefix(".") && !$0.contains("/.") }
            .map { ($0, extracted.appendingPathComponent($0)) }
        guard !entries.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        entries.sort { a, b in
            if a.path == "mimetype" { return true }
            if b.path == "mimetype" { return false }
            return a.path < b.path
        }
        var zip = Data()
        var central = Data()
        for entry in entries {
            let data = try Data(contentsOf: entry.url)
            let store = entry.path == "mimetype"
            let payload = store ? data : (deflate(data) ?? data)
            let method: UInt16 = (!store && payload.count < data.count) ? 8 : 0
            let body = method == 8 ? payload : data
            let crc = crc32(data)
            let nameBytes = Data(entry.path.utf8)
            let offset = UInt32(zip.count)
            zip.append(le32(0x04034b50)); zip.append(le16(20)); zip.append(le16(0x0800))
            zip.append(le16(method)); zip.append(le16(0)); zip.append(le16(0x21))
            zip.append(le32(crc)); zip.append(le32(UInt32(body.count))); zip.append(le32(UInt32(data.count)))
            zip.append(le16(UInt16(nameBytes.count))); zip.append(le16(0))
            zip.append(nameBytes); zip.append(body)
            central.append(le32(0x02014b50)); central.append(le16(20)); central.append(le16(20))
            central.append(le16(0x0800)); central.append(le16(method)); central.append(le16(0)); central.append(le16(0x21))
            central.append(le32(crc)); central.append(le32(UInt32(body.count))); central.append(le32(UInt32(data.count)))
            central.append(le16(UInt16(nameBytes.count)))
            central.append(le16(0)); central.append(le16(0)); central.append(le16(0)); central.append(le16(0))
            central.append(le32(0)); central.append(le32(offset))
            central.append(nameBytes)
        }
        let centralOffset = UInt32(zip.count)
        zip.append(central)
        zip.append(le32(0x06054b50)); zip.append(le16(0)); zip.append(le16(0))
        zip.append(le16(UInt16(entries.count))); zip.append(le16(UInt16(entries.count)))
        zip.append(le32(UInt32(central.count))); zip.append(le32(centralOffset)); zip.append(le16(0))
        try zip.write(to: destination, options: .atomic)
        return destination
    }

    private static func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private static func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }

    /// zip 方法 8。Apple 的 COMPRESSION_ZLIB 输出本身就是 raw deflate，没有 zlib 头尾，原样使用
    private static func deflate(_ data: Data) -> Data? {
        guard data.count > 16 else { return nil }
        let capacity = data.count + 64
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                compression_encode_buffer(dst.baseAddress!.assumingMemoryBound(to: UInt8.self), capacity,
                                          src.baseAddress!.assumingMemoryBound(to: UInt8.self), data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return output.prefix(written)
    }
}
