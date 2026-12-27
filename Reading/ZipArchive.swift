import Foundation
import Compression

/// 只读 ZIP 解压：中央目录解析，支持 store / deflate / ZIP64。
nonisolated enum ZipArchive {
    private static let maxEntrySize = 300 * 1024 * 1024

    static func extract(_ source: URL, to destination: URL) throws {
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        let count = data.count

        func le(_ offset: Int, _ length: Int) throws -> Int {
            guard offset >= 0, offset + length <= count else { throw EPUBError.badZip("读取越界") }
            var value: UInt64 = 0
            for i in 0..<length {
                value |= UInt64(data[data.startIndex + offset + i]) << (8 * UInt64(i))
            }
            guard value <= UInt64(Int.max) else { throw EPUBError.badZip("数值过大") }
            return Int(value)
        }
        func bytes(_ offset: Int, _ length: Int) throws -> Data {
            guard offset >= 0, length >= 0, offset <= count, length <= count - offset else {
                throw EPUBError.badZip("长度越界")
            }
            let start = data.startIndex + offset
            return data.subdata(in: start..<(start + length))
        }

        // 1. 从尾部向前找 EOCD
        guard count >= 22 else { throw EPUBError.badZip("文件过小") }
        var eocd = -1
        var p = count - 22
        let lowest = max(0, count - 22 - 65535)
        while p >= lowest {
            if try le(p, 4) == 0x06054b50 { eocd = p; break }
            p -= 1
        }
        guard eocd >= 0 else { throw EPUBError.badZip("找不到中央目录") }

        var entryCount = try le(eocd + 10, 2)
        var cursor = try le(eocd + 16, 4)

        // 2. ZIP64
        if eocd >= 20, try le(eocd - 20, 4) == 0x07064b50 {
            let z64 = try le(eocd - 20 + 8, 8)
            if try le(z64, 4) == 0x06064b50 {
                entryCount = try le(z64 + 32, 8)
                cursor = try le(z64 + 48, 8)
            }
        }
        guard entryCount <= 100_000 else { throw EPUBError.badZip("条目过多") }

        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let gbk = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))

        var totalUncompressed = 0
        for _ in 0..<entryCount {
            guard try le(cursor, 4) == 0x02014b50 else { throw EPUBError.badZip("目录项签名错误") }
            let flags = try le(cursor + 8, 2)
            let method = try le(cursor + 10, 2)
            var compressed = try le(cursor + 20, 4)
            var uncompressed = try le(cursor + 24, 4)
            let nameLength = try le(cursor + 28, 2)
            let extraLength = try le(cursor + 30, 2)
            let commentLength = try le(cursor + 32, 2)
            var localOffset = try le(cursor + 42, 4)
            let nameData = try bytes(cursor + 46, nameLength)

            // ZIP64 扩展字段：只包含主记录中写成 0xFFFFFFFF 的项，顺序固定
            var e = cursor + 46 + nameLength
            let extraEnd = e + extraLength
            while e + 4 <= extraEnd {
                let id = try le(e, 2)
                let size = try le(e + 2, 2)
                if id == 0x0001 {
                    var f = e + 4
                    if uncompressed == 0xFFFF_FFFF { uncompressed = try le(f, 8); f += 8 }
                    if compressed == 0xFFFF_FFFF { compressed = try le(f, 8); f += 8 }
                    if localOffset == 0xFFFF_FFFF { localOffset = try le(f, 8) }
                }
                e += 4 + size
            }
            cursor = extraEnd + commentLength

            let utf8 = String(data: nameData, encoding: .utf8)
            guard let name = (flags & 0x800 != 0 ? utf8 : (utf8 ?? String(data: nameData, encoding: gbk))),
                  !name.isEmpty else { throw EPUBError.badZip("文件名无法解码") }
            if flags & 0x1 != 0 { throw EPUBError.badZip("文件已加密") }

            // 防 zip-slip
            let parts = name.split(separator: "/").map(String.init)
            if parts.contains("..") || name.hasPrefix("/") { continue }
            if name.hasSuffix("/") || parts.isEmpty { continue }
            let target = parts.reduce(destination) { $0.appendingPathComponent($1) }

            guard try le(localOffset, 4) == 0x04034b50 else { throw EPUBError.badZip("本地头错误") }
            let localNameLength = try le(localOffset + 26, 2)
            let localExtraLength = try le(localOffset + 28, 2)
            let dataStart = localOffset + 30 + localNameLength + localExtraLength
            let payload = try bytes(dataStart, compressed)

            guard uncompressed <= maxEntrySize else { throw EPUBError.badZip("单个文件过大") }
            totalUncompressed += uncompressed
            guard totalUncompressed <= 1024 * 1024 * 1024 else { throw EPUBError.badZip("解压总量过大") }
            guard target.standardizedFileURL.path.hasPrefix(destination.standardizedFileURL.path + "/") else { continue }
            let output: Data
            switch method {
            case 0: output = payload
            case 8: output = try inflate(payload, expected: uncompressed)
            default: throw EPUBError.badZip("不支持的压缩方式 \(method)")
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try output.write(to: target)
        }
    }

    /// 一次性解码，输出缓冲区定长，不会死循环。COMPRESSION_ZLIB 即 raw deflate。
    private static func inflate(_ input: Data, expected: Int) throws -> Data {
        if expected == 0 { return Data() }
        var output = Data(count: expected + 1)
        let written = output.withUnsafeMutableBytes { out -> Int in
            input.withUnsafeBytes { src -> Int in
                guard let d = out.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(d, expected + 1, s, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expected else { throw EPUBError.badZip("解压长度不符") }
        output.count = written
        return output
    }
}
