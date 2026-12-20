import Foundation
import FigCore

public enum ZipVerifier {
    /// 校验 ZIP 结构完整性（EOCD、中央目录起始签名、条目数），不校验加密条目内容。
    public static func verify(url: URL) throws -> Int {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch {
            throw FigError.cloud("无法读取压缩包：\(error.localizedDescription)")
        }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 22 else { throw FigError.cloud("ZIP 文件过小") }
        let tailSize = min(fileSize, 65557)
        try handle.seek(toOffset: fileSize - tailSize)
        let tail = try handle.read(upToCount: Int(tailSize)) ?? Data()
        guard let r = findEOCD(in: tail) else { throw FigError.cloud("ZIP 缺少中央目录结尾记录") }
        func u16(_ offset: Int) -> UInt16 {
            UInt16(tail[tail.startIndex + offset]) | (UInt16(tail[tail.startIndex + offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            let b = tail.startIndex + offset
            return UInt32(tail[b]) | (UInt32(tail[b + 1]) << 8) | (UInt32(tail[b + 2]) << 16) | (UInt32(tail[b + 3]) << 24)
        }
        let entries = Int(u16(r + 10))
        let centralSize = u32(r + 12)
        let centralOffset = u32(r + 16)
        let centralStart = UInt64(centralOffset)
        guard centralStart + UInt64(centralSize) <= fileSize else {
            throw FigError.cloud("ZIP 中央目录越界")
        }
        if entries > 0, centralOffset != 0xFFFF_FFFF, centralSize != 0xFFFF_FFFF {
            try handle.seek(toOffset: centralStart)
            let sig = try handle.read(upToCount: 4) ?? Data()
            let expected: [UInt8] = [0x50, 0x4B, 0x01, 0x02]
            guard Array(sig) == expected else { throw FigError.cloud("ZIP 中央目录签名损坏") }
        }
        return entries
    }

    private static func findEOCD(in data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { return nil }
        var i = bytes.count - 22
        while i >= 0 {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 {
                let commentLen = Int(bytes[i + 20]) | (Int(bytes[i + 21]) << 8)
                if i + 22 + commentLen == bytes.count { return i }
            }
            i -= 1
        }
        return nil
    }
}
