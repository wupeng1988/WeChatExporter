import Foundation
import FigCore

@_silgen_name("ZSTD_getFrameContentSize")
private func fig_ZSTD_getFrameContentSize(_ src: UnsafeRawPointer, _ srcSize: Int) -> UInt64

@_silgen_name("ZSTD_decompress")
private func fig_ZSTD_decompress(_ dst: UnsafeMutableRawPointer, _ dstCapacity: Int, _ src: UnsafeRawPointer, _ compressedSize: Int) -> Int

@_silgen_name("ZSTD_isError")
private func fig_ZSTD_isError(_ code: Int) -> UInt32

public enum Zstd {
    public static let frameMagic: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]

    public static func isZstdFrame(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return Array(data.prefix(4)) == frameMagic
    }

    public static func decompress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        return data.withUnsafeBytes { raw -> Data? in
            guard let base = raw.baseAddress else { return nil }
            let size = fig_ZSTD_getFrameContentSize(base, data.count)
            // ZSTD_CONTENTSIZE_ERROR = UInt64.max - 1, UNKNOWN = UInt64.max
            guard size < UInt64.max - 1, size <= 512 * 1024 * 1024 else { return nil }
            var out = Data(count: Int(size))
            let result = out.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return 0 }
                return fig_ZSTD_decompress(dstBase, Int(size), base, data.count)
            }
            guard fig_ZSTD_isError(result) == 0 else { return nil }
            if result != Int(size) { out = out.prefix(result) }
            return out
        }
    }
}
