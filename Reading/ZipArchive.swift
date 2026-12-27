import Foundation
import Compression

/// 极简 ZIP 读取器：只支持 EPUB 需要的 store / deflate 两种压缩方式。
enum ZipError: Error {
    case notAZip
    case unsupportedMethod(UInt16)
    case inflateFailed
    case entryNotFound(String)
}

struct ZipEntry {
    var name: String
    var method: UInt16
    var compressedSize: Int
    var uncompressedSize: Int
    var localHeaderOffset: Int
}

final class ZipArchive {
    private let data: Data
    private(set) var entries: [ZipEntry] = []

    init(data: Data) throws {
        self.data = data
        try parseCentralDirectory()
    }

    convenience init(url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    private func u16(_ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func u32(_ offset: Int) -> UInt32 {
        UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    private func parseCentralDirectory() throws {
        // 找 End Of Central Directory 记录（签名 PK\x05\x06），从尾部向前找
        let minSize = 22
        guard data.count >= minSize else { throw ZipError.notAZip }
        var eocd = -1
        let searchStart = max(0, data.count - minSize - 65536)
        var i = data.count - minSize
        while i >= searchStart {
            if data[i] == 0x50, data[i + 1] == 0x4B, data[i + 2] == 0x05, data[i + 3] == 0x06 {
                eocd = i
                break
            }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = Int(u16(eocd + 10))
        var offset = Int(u32(eocd + 16))
        for _ in 0..<count {
            guard offset + 46 <= data.count,
                  data[offset] == 0x50, data[offset + 1] == 0x4B,
                  data[offset + 2] == 0x01, data[offset + 3] == 0x02 else { break }
            let method = u16(offset + 10)
            var compressedSize = Int(u32(offset + 20))
            var uncompressedSize = Int(u32(offset + 24))
            let nameLength = Int(u16(offset + 28))
            let extraLength = Int(u16(offset + 30))
            let commentLength = Int(u16(offset + 32))
            var localOffset = Int(u32(offset + 42))
            // ZIP64 扩展字段（大文件时尺寸/偏移存在这里）
            var extraPos = offset + 46 + nameLength
            let extraEnd = extraPos + extraLength
            while extraPos + 4 <= extraEnd, extraEnd <= data.count {
                let fieldID = u16(extraPos)
                let fieldSize = Int(u16(extraPos + 2))
                if fieldID == 0x0001 {
                    var p = extraPos + 4
                    func u64() -> Int {
                        var v = 0
                        for i in 0..<8 { v |= Int(data[p + i]) << (8 * i) }
                        p += 8
                        return v
                    }
                    if uncompressedSize == 0xFFFFFFFF { uncompressedSize = u64() }
                    if compressedSize == 0xFFFFFFFF { compressedSize = u64() }
                    if localOffset == 0xFFFFFFFF { localOffset = u64() }
                }
                extraPos += 4 + fieldSize
            }
            guard offset + 46 + nameLength + extraLength + commentLength <= data.count else { break }
            let nameData = data.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            if !name.hasSuffix("/") {
                entries.append(ZipEntry(name: name, method: method,
                                        compressedSize: compressedSize,
                                        uncompressedSize: uncompressedSize,
                                        localHeaderOffset: localOffset))
            }
            offset += 46 + nameLength + extraLength + commentLength
        }
    }

    func entry(named name: String) -> ZipEntry? {
        entries.first { $0.name == name }
    }

    func data(for entry: ZipEntry) throws -> Data {
        let offset = entry.localHeaderOffset
        guard offset + 30 <= data.count else { throw ZipError.notAZip }
        let nameLength = Int(u16(offset + 26))
        let extraLength = Int(u16(offset + 28))
        let start = offset + 30 + nameLength + extraLength
        let end = start + entry.compressedSize
        guard end <= data.count else { throw ZipError.notAZip }
        let compressed = data.subdata(in: start..<end)
        switch entry.method {
        case 0:
            return compressed
        case 8:
            return try inflate(compressed, expectedSize: entry.uncompressedSize)
        default:
            throw ZipError.unsupportedMethod(entry.method)
        }
    }

    func data(named name: String) throws -> Data {
        guard let entry = entry(named: name) else { throw ZipError.entryNotFound(name) }
        return try data(for: entry)
    }

    /// 用系统 Compression 框架解 raw deflate（ZIP 的压缩格式）。
    private func inflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        var output = Data()
        output.reserveCapacity(expectedSize)
        let bufferSize = 65536
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { dstBuffer.deallocate() }

        var stream = compression_stream(
            dst_ptr: dstBuffer, dst_size: 0,
            src_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError.inflateFailed
        }
        defer { compression_stream_destroy(&stream) }

        var status = COMPRESSION_STATUS_OK
        compressed.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            stream.src_ptr = base.assumingMemoryBound(to: UInt8.self)
            stream.src_size = compressed.count
            var stalled = false
            repeat {
                stream.dst_ptr = dstBuffer
                stream.dst_size = bufferSize
                status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    output.append(dstBuffer, count: produced)
                } else if status == COMPRESSION_STATUS_OK {
                    stalled = true
                }
            } while status == COMPRESSION_STATUS_OK && !stalled
        }
        guard status == COMPRESSION_STATUS_END else { throw ZipError.inflateFailed }
        return output
    }

    /// 把全部条目解压到目录，返回解压根目录。
    func extractAll(to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        for entry in entries {
            // 防路径穿越
            let safeName = entry.name.replacingOccurrences(of: "../", with: "")
            let destination = directory.appendingPathComponent(safeName)
            try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try data(for: entry).write(to: destination)
        }
    }
}
