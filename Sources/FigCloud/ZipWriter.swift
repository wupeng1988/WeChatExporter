import CommonCrypto
import Compression
import Foundation
import FigCore

public struct ZipEntryInfo: Equatable, Sendable {
    public let path: String
    public let uncompressedSize: UInt64
    public let compressedSize: UInt64
    public let crc32: UInt32
    public let encrypted: Bool
    public let localHeaderOffset: UInt64
    public let method: UInt16
}

public final class ZipWriter {
    private let outputURL: URL
    private let handle: FileHandle
    private let password: String?
    private var offset: UInt64 = 0
    public private(set) var entries: [ZipEntryInfo] = []
    private var finished = false

    public init(outputURL: URL, password: String? = nil) throws {
        self.outputURL = outputURL
        self.password = password?.isEmpty == false ? password : nil
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        self.handle = try FileHandle(forWritingTo: outputURL)
    }

    deinit {
        if !finished { try? handle.close() }
    }

    public func addFile(relativePath: String, data: Data) throws {
        try addEntry(relativePath: relativePath, source: nil, data: data, progress: nil)
    }

    public func addFile(relativePath: String, sourceURL: URL, progress: ((Int64) -> Void)? = nil) throws {
        try addEntry(relativePath: relativePath, source: sourceURL, data: nil, progress: progress)
    }

    public func finish() throws {
        guard !finished else { return }
        let centralStart = offset
        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let needsZip64Size = entry.uncompressedSize >= 0xFFFF_FFFF || entry.compressedSize >= 0xFFFF_FFFF
            let needsZip64Offset = entry.localHeaderOffset >= 0xFFFF_FFFF
            var extra = Data()
            if entry.encrypted {
                extra.append(Self.aesExtra(actualMethod: entry.method, strength: 3))
            }
            if needsZip64Size || needsZip64Offset {
                var payload = Data()
                if needsZip64Size {
                    payload.appendLittleEndian(entry.uncompressedSize)
                    payload.appendLittleEndian(entry.compressedSize)
                }
                if needsZip64Offset {
                    payload.appendLittleEndian(entry.localHeaderOffset)
                }
                extra.append(Self.extraField(id: 0x0001, payload: payload))
            }
            // central header
            var central = Data()
            central.appendUInt32(0x02014b50)
            central.appendUInt16(0x033F) // version made by: UNIX, 6.3? simple
            central.appendUInt16(entry.encrypted ? 51 : ((needsZip64Size || needsZip64Offset) ? 45 : 20))
            central.appendUInt16(entry.encrypted ? 0x0801 : 0x0800) // UTF-8 + encrypted flag
            central.appendUInt16(entry.encrypted ? 99 : entry.method)
            central.appendUInt16(Self.dosTime(Date()))
            central.appendUInt16(Self.dosDate(Date()))
            central.appendUInt32(entry.encrypted ? 0 : entry.crc32)
            central.appendUInt32(UInt32(min(entry.compressedSize, UInt64(0xFFFF_FFFF))))
            central.appendUInt32(UInt32(min(entry.uncompressedSize, UInt64(0xFFFF_FFFF))))
            central.appendUInt16(UInt16(nameData.count))
            central.appendUInt16(UInt16(extra.count))
            central.appendUInt16(0) // comment
            central.appendUInt16(0) // disk
            central.appendUInt16(0) // internal attrs
            central.appendUInt32(UInt32(0o100644) << 16) // external attrs: -rw-r--r--
            central.appendUInt32(UInt32(min(entry.localHeaderOffset, UInt64(0xFFFF_FFFF))))
            central.append(nameData)
            central.append(extra)
            try write(central)
        }
        let centralEnd = offset
        let centralSize = centralEnd - centralStart
        let needZip64 = entries.count >= 0xFFFF || centralStart >= 0xFFFF_FFFF || centralSize >= 0xFFFF_FFFF

        if needZip64 {
            let zip64Offset = offset
            var eocd64 = Data()
            eocd64.appendUInt32(0x06064b50)
            eocd64.appendUInt64(44) // size of remaining record
            eocd64.appendUInt16(45)
            eocd64.appendUInt16(45)
            eocd64.appendUInt32(0)
            eocd64.appendUInt32(0)
            eocd64.appendUInt64(UInt64(entries.count))
            eocd64.appendUInt64(UInt64(entries.count))
            eocd64.appendUInt64(centralSize)
            eocd64.appendUInt64(centralStart)
            try write(eocd64)
            var locator = Data()
            locator.appendUInt32(0x07064b50)
            locator.appendUInt32(0)
            locator.appendUInt64(zip64Offset)
            locator.appendUInt32(1)
            try write(locator)
        }

        var eocd = Data()
        eocd.appendUInt32(0x06054b50)
        eocd.appendUInt16(0)
        eocd.appendUInt16(0)
        eocd.appendUInt16(UInt16(min(entries.count, 0xFFFF)))
        eocd.appendUInt16(UInt16(min(entries.count, 0xFFFF)))
        eocd.appendUInt32(UInt32(min(centralSize, UInt64(0xFFFF_FFFF))))
        eocd.appendUInt32(UInt32(min(centralStart, UInt64(0xFFFF_FFFF))))
        eocd.appendUInt16(0)
        try write(eocd)
        try handle.synchronize()
        try handle.close()
        finished = true
    }

    public func abort() {
        try? handle.close()
        try? FileManager.default.removeItem(at: outputURL)
        finished = true
    }

    private func addEntry(relativePath: String, source: URL?, data: Data?, progress: ((Int64) -> Void)?) throws {
        let path = relativePath.replacingOccurrences(of: "\\", with: "/")
        let nameData = Data(path.utf8)
        guard nameData.count <= 65535 else { throw FigError.cloud("文件名过长：\(path)") }
        let headerOffset = offset
        let aes = password != nil
        let compressionMethod: UInt16 = 8
        let methodField: UInt16 = aes ? 99 : compressionMethod

        var localExtra = Data()
        if aes {
            localExtra.append(Self.aesExtra(actualMethod: compressionMethod, strength: 3))
        } else {
            localExtra = Data()
        }

        // 先写占位本地头，流式写入后再回填 crc/大小
        var local = Data()
        local.appendUInt32(0x04034b50)
        local.appendUInt16(aes ? 51 : 20)
        local.appendUInt16(aes ? 0x0801 : 0x0800)
        local.appendUInt16(methodField)
        local.appendUInt16(Self.dosTime(Date()))
        local.appendUInt16(Self.dosDate(Date()))
        local.appendUInt32(0)
        local.appendUInt32(0)
        local.appendUInt32(0)
        local.appendUInt16(UInt16(nameData.count))
        local.appendUInt16(UInt16(localExtra.count))
        local.append(nameData)
        local.append(localExtra)
        try write(local)

        var crypto: EntryCrypto?
        if aes, let password {
            crypto = try EntryCrypto(password: password)
            try write(crypto!.salt + crypto!.verifier)
        }

        let deflate = DeflateEncoder()
        var crc: UInt32 = 0
        var uncompressed: UInt64 = 0
        var compressedPayload: UInt64 = 0

        func consumeCompressed(_ chunk: Data) throws {
            guard !chunk.isEmpty else { return }
            var out = chunk
            if let crypto {
                out = try crypto.encrypt(out)
            }
            compressedPayload += UInt64(out.count)
            try write(out)
        }

        if let data {
            crc = CRC32.checksum(data)
            uncompressed = UInt64(data.count)
            let compressed = try deflate.process(data, final: true)
            try consumeCompressed(compressed)
        } else if let source {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            var readTotal: Int64 = 0
            while true {
                let chunk = try input.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                crc = CRC32.update(crc, data: chunk)
                uncompressed += UInt64(chunk.count)
                readTotal += Int64(chunk.count)
                let compressed = try deflate.process(chunk, final: false)
                try consumeCompressed(compressed)
                progress?(readTotal)
            }
            let tail = try deflate.finish()
            try consumeCompressed(tail)
        }

        var authCode = Data()
        if let crypto {
            authCode = try crypto.finalizeAuth()
            try write(authCode)
        }

        let compressedSizeField: UInt64
        if aes {
            compressedSizeField = 16 + 2 + compressedPayload + UInt64(authCode.count)
        } else {
            compressedSizeField = compressedPayload
        }
        let endOffset = offset
        let needsZip64Local = uncompressed >= 0xFFFF_FFFF || compressedSizeField >= 0xFFFF_FFFF
        if needsZip64Local {
            // 当前实现仅支持 <4GB 单文件；超出请分卷或后续扩展 ZIP64 local header
            throw FigError.cloud("单个文件超过 4GB 暂不支持打包：\(path)")
        }
        // 回填本地头中的 crc、compressed size、uncompressed size
        try handle.seek(toOffset: headerOffset + 14)
        var patch = Data()
        patch.appendUInt32(aes ? 0 : crc)
        patch.appendUInt32(UInt32(compressedSizeField))
        patch.appendUInt32(UInt32(uncompressed))
        try handle.write(contentsOf: patch)
        try handle.seek(toOffset: endOffset)
        offset = endOffset

        entries.append(ZipEntryInfo(
            path: path, uncompressedSize: uncompressed, compressedSize: compressedSizeField,
            crc32: crc, encrypted: aes, localHeaderOffset: headerOffset, method: compressionMethod
        ))
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    // MARK: - ZIP helpers

    private static func aesExtra(actualMethod: UInt16, strength: UInt8) -> Data {
        var payload = Data()
        payload.appendUInt16(2) // AE-2
        payload.append(contentsOf: [0x41, 0x45]) // "AE"
        payload.append(strength)
        payload.appendUInt16(actualMethod)
        return extraField(id: 0x9901, payload: payload)
    }

    private static func extraField(id: UInt16, payload: Data) -> Data {
        var data = Data()
        data.appendUInt16(id)
        data.appendUInt16(UInt16(payload.count))
        data.append(payload)
        return data
    }

    private static func dosTime(_ date: Date) -> UInt16 {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.hour, .minute, .second], from: date)
        let hour = UInt16(c.hour ?? 0)
        let minute = UInt16(c.minute ?? 0)
        let second = UInt16((c.second ?? 0) / 2)
        return (hour << 11) | (minute << 5) | second
    }

    private static func dosDate(_ date: Date) -> UInt16 {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day], from: date)
        let year = max(0, (c.year ?? 1980) - 1980)
        let month = UInt16(c.month ?? 1)
        let day = UInt16(c.day ?? 1)
        return (UInt16(year) << 9) | (month << 5) | day
    }
}

// MARK: - Deflate stream

private enum DeflateError: Error { case failed }

private final class DeflateEncoder {
    private var stream: UnsafeMutablePointer<compression_stream>

    init() {
        stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB)
    }

    deinit {
        compression_stream_destroy(stream)
        stream.deallocate()
    }

    func process(_ input: Data, final: Bool) throws -> Data {
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        try input.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                if final { return }
                return
            }
            var remaining = input.count
            var ptr = base
            while true {
                stream.pointee.src_ptr = ptr
                stream.pointee.src_size = remaining
                let bufferCount = buffer.count
                let status = buffer.withUnsafeMutableBytes { dstRaw -> compression_status in
                    stream.pointee.dst_ptr = dstRaw.bindMemory(to: UInt8.self).baseAddress!
                    stream.pointee.dst_size = bufferCount
                    return compression_stream_process(stream, final ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                }
                let produced = bufferCount - stream.pointee.dst_size
                if produced > 0 { output.append(contentsOf: buffer[0..<produced]) }
                let consumed = remaining - stream.pointee.src_size
                ptr = ptr.advanced(by: consumed)
                remaining = stream.pointee.src_size
                if status == COMPRESSION_STATUS_ERROR { throw DeflateError.failed }
                if status == COMPRESSION_STATUS_END { break }
                if !final {
                    if remaining == 0 && produced < bufferCount { break }
                } else {
                    if remaining == 0 && produced == 0 && status == COMPRESSION_STATUS_OK {
                        // 理论上仅在异常情况下发生，避免死循环
                        break
                    }
                }
            }
        }
        return output
    }

    func finish() throws -> Data {
        try process(Data(), final: true)
    }
}

// MARK: - AES-CTR + HMAC (WinZip AES-256)

private final class EntryCrypto {
    let salt: Data
    let verifier: Data
    private let encryptionKey: [UInt8]
    private let authKey: [UInt8]
    private var hmach: HMACSHA1
    private var ctr: AESCTR

    init(password: String) throws {
        var rng = SystemRandomNumberGenerator()
        salt = Data((0..<16).map { _ in UInt8.random(in: 0...255, using: &rng) })
        let derived = try ZipCrypto.pbkdf2SHA1(password: password, salt: salt, iterations: 1000, length: 66)
        encryptionKey = Array(derived[0..<32])
        authKey = Array(derived[32..<64])
        verifier = Data(derived[64..<66])
        hmach = HMACSHA1(key: authKey)
        ctr = AESCTR(key: encryptionKey)
    }

    func encrypt(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return data }
        let out = try ctr.xor(data)
        hmach.update(out)
        return out
    }

    func finalizeAuth() throws -> Data {
        let mac = hmach.finalize()
        return Data(mac.prefix(10))
    }
}

private enum ZipCrypto {
    static func pbkdf2SHA1(password: String, salt: Data, iterations: UInt32, length: Int) throws -> [UInt8] {
        var derived = [UInt8](repeating: 0, count: length)
        let pwd = Array(password.utf8)
        let status = pwd.withUnsafeBufferPointer { pwdPtr in
            salt.withUnsafeBytes { saltRaw in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwdPtr.baseAddress?.withMemoryRebound(to: CChar.self, capacity: pwd.count) { $0 },
                    pwd.count,
                    saltRaw.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                    iterations,
                    &derived,
                    length
                )
            }
        }
        guard status == kCCSuccess else { throw FigError.cloud("PBKDF2 失败: \(status)") }
        return derived
    }
}

private final class AESCTR {
    private let key: [UInt8]
    private var counter = [UInt8](repeating: 0, count: 16)
    private var keystream: [UInt8] = []
    private var keystreamOffset = 0

    init(key: [UInt8]) {
        self.key = key
        counter[0] = 1 // little-endian counter starting at 1
    }

    func xor(_ data: Data) throws -> Data {
        var out = [UInt8](repeating: 0, count: data.count)
        let input = [UInt8](data)
        var i = 0
        while i < input.count {
            if keystreamOffset >= keystream.count {
                try refill()
            }
            let blockAvailable = keystream.count - keystreamOffset
            let n = min(blockAvailable, input.count - i)
            for j in 0..<n {
                out[i + j] = input[i + j] ^ keystream[keystreamOffset + j]
            }
            keystreamOffset += n
            i += n
        }
        return Data(out)
    }

    private func refill() throws {
        let blocks = 256 // 4096 bytes
        var counters = [UInt8](repeating: 0, count: blocks * 16)
        for b in 0..<blocks {
            for k in 0..<16 { counters[b * 16 + k] = counter[k] }
            incrementCounter()
        }
        var encrypted = [UInt8](repeating: 0, count: blocks * 16)
        var moved = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionECBMode),
            key, key.count, nil, counters, counters.count, &encrypted, encrypted.count, &moved
        )
        guard status == kCCSuccess else { throw FigError.cloud("AES 加密失败: \(status)") }
        keystream = encrypted
        keystreamOffset = 0
    }

    private func incrementCounter() {
        for i in 0..<16 {
            counter[i] = counter[i] &+ 1
            if counter[i] != 0 { break }
        }
    }
}

private final class HMACSHA1 {
    private var ctx = CCHmacContext()
    init(key: [UInt8]) {
        key.withUnsafeBufferPointer { ptr in
            CCHmacInit(&ctx, CCHmacAlgorithm(kCCHmacAlgSHA1), ptr.baseAddress, key.count)
        }
    }
    func update(_ data: Data) {
        data.withUnsafeBytes { raw in
            CCHmacUpdate(&ctx, raw.baseAddress, data.count)
        }
    }
    func finalize() -> [UInt8] {
        var out = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CCHmacFinal(&ctx, &out)
        return out
    }
}

// MARK: - CRC32

public enum CRC32 {
    private static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            table[i] = c
        }
        return table
    }()

    public static func update(_ crc: UInt32, data: Data) -> UInt32 {
        var c = crc ^ 0xFFFF_FFFF
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for b in bytes {
                c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8)
            }
        }
        return c ^ 0xFFFF_FFFF
    }

    public static func checksum(_ data: Data) -> UInt32 {
        update(0, data: data)
    }
}

// MARK: - Data little-endian helpers

extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendUInt32(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendUInt64(_ value: UInt64) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendLittleEndian(_ value: UInt64) {
        appendUInt64(value)
    }
}
