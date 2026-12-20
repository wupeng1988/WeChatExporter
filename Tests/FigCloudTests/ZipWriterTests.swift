import Foundation
import Testing
@testable import FigCloud
@testable import FigCore

private func tempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func run(_ exe: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let out = Pipe()
    let err = Pipe()
    p.standardOutput = out
    p.standardError = err
    do { try p.run() } catch { return (-1, "\(error)") }
    p.waitUntilExit()
    let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus, o + e)
}

@Test func zipWriterUnencryptedRoundTripWithSystemUnzip() throws {
    let dir = try tempDir("fig-zip")
    defer { try? FileManager.default.removeItem(at: dir) }
    let zipURL = dir.appendingPathComponent("test.zip")
    let writer = try ZipWriter(outputURL: zipURL)
    try writer.addFile(relativePath: "index.html", data: Data("<h1>你好</h1>".utf8))
    try writer.addFile(relativePath: "conv/a/part-0001.html", data: Data(String(repeating: "abc123", count: 5000).utf8))
    try writer.addFile(relativePath: "empty.txt", data: Data())
    try writer.addFile(relativePath: "bin/data.bin", data: Data((0..<256).map { UInt8($0) }))
    try writer.finish()

    #expect(writer.entries.count == 4)
    let (status, output) = run("/usr/bin/unzip", ["-t", zipURL.path])
    #expect(status == 0, "unzip -t failed: \(output)")
    let extractDir = dir.appendingPathComponent("out")
    let (xstatus, xout) = run("/usr/bin/unzip", ["-q", zipURL.path, "-d", extractDir.path])
    #expect(xstatus == 0, "unzip extract failed: \(xout)")
    #expect(try String(contentsOf: extractDir.appendingPathComponent("index.html"), encoding: .utf8) == "<h1>你好</h1>")
    #expect(try String(contentsOf: extractDir.appendingPathComponent("conv/a/part-0001.html"), encoding: .utf8).count == 30000)
    #expect(try Data(contentsOf: extractDir.appendingPathComponent("bin/data.bin")) == Data((0..<256).map { UInt8($0) }))
    #expect(try Data(contentsOf: extractDir.appendingPathComponent("empty.txt")).isEmpty)
}

@Test func zipWriterStreamingLargeFile() throws {
    let dir = try tempDir("fig-zip-large")
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("big.dat")
    var original = Data()
    for i in 0..<3_000_000 { original.append(UInt8((i * 31 + 7) & 0xFF)) }
    try original.write(to: source)
    let zipURL = dir.appendingPathComponent("large.zip")
    let writer = try ZipWriter(outputURL: zipURL)
    try writer.addFile(relativePath: "dir/big.dat", sourceURL: source)
    try writer.finish()
    let extractDir = dir.appendingPathComponent("out")
    let (status, output) = run("/usr/bin/unzip", ["-q", zipURL.path, "-d", extractDir.path])
    #expect(status == 0, "unzip failed: \(output)")
    #expect(try Data(contentsOf: extractDir.appendingPathComponent("dir/big.dat")) == original)
}

@Test func zipWriterAES256RoundTripWithSystemBsdtar() throws {
    let dir = try tempDir("fig-zip-aes")
    defer { try? FileManager.default.removeItem(at: dir) }
    let zipURL = dir.appendingPathComponent("aes.zip")
    let writer = try ZipWriter(outputURL: zipURL, password: "test123")
    try writer.addFile(relativePath: "hello.txt", data: Data("hello aes zip\n".utf8))
    try writer.addFile(relativePath: "sub/large.txt", data: Data(String(repeating: "数据", count: 2000).utf8))
    try writer.finish()
    let allEncrypted = writer.entries.allSatisfy { $0.encrypted }
    #expect(allEncrypted)

    // 系统 unzip 不支持 AES zip
    let (ustatus, _) = run("/usr/bin/unzip", ["-P", "test123", "-t", zipURL.path])
    #expect(ustatus != 0)

    let extractDir = dir.appendingPathComponent("out")
    try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
    let (status, output) = run("/usr/bin/bsdtar", ["-xf", zipURL.path, "-C", extractDir.path, "--passphrase", "test123"])
    #expect(status == 0, "bsdtar failed: \(output)")
    #expect(try String(contentsOf: extractDir.appendingPathComponent("hello.txt"), encoding: .utf8) == "hello aes zip\n")
    #expect(try String(contentsOf: extractDir.appendingPathComponent("sub/large.txt"), encoding: .utf8).count == 4000)

    // 错误密码应失败
    let badDir = dir.appendingPathComponent("bad")
    try FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
    let (badStatus, _) = run("/usr/bin/bsdtar", ["-xf", zipURL.path, "-C", badDir.path, "--passphrase", "wrong"])
    #expect(badStatus != 0)
}

@Test func crc32KnownVector() {
    #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF43926)
    #expect(CRC32.checksum(Data()) == 0)
}

@Test func zipVerifierChecksStructure() throws {
    let dir = try tempDir("fig-zip-verify")
    defer { try? FileManager.default.removeItem(at: dir) }
    let zipURL = dir.appendingPathComponent("ok.zip")
    let writer = try ZipWriter(outputURL: zipURL)
    try writer.addFile(relativePath: "a.txt", data: Data("hello".utf8))
    try writer.addFile(relativePath: "b/c.txt", data: Data("world".utf8))
    try writer.finish()
    #expect(try ZipVerifier.verify(url: zipURL) == 2)

    let badURL = dir.appendingPathComponent("bad.zip")
    try Data("not a zip".utf8).write(to: badURL)
    #expect(throws: Error.self) { _ = try ZipVerifier.verify(url: badURL) }

    let truncated = dir.appendingPathComponent("trunc.zip")
    let full = try Data(contentsOf: zipURL)
    try full.prefix(full.count - 10).write(to: truncated)
    #expect(throws: Error.self) { _ = try ZipVerifier.verify(url: truncated) }
}
