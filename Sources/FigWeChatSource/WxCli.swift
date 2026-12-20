import Foundation
import FigCore

public final class WxCliTool {
    public let executable: URL

    public init?(executable: URL? = WeChatAccountLocator.wxCliExecutable()) {
        guard let executable else { return nil }
        self.executable = executable
    }

    public func run(_ args: [String], timeout: TimeInterval? = 120) throws -> ProcessResult {
        try ProcessRunner.run(executable: executable, arguments: args, timeout: timeout)
    }

    public func status() -> String? {
        (try? run(["status"], timeout: 30))?.stdout
    }

    public func hasKey(accountID: String) -> Bool {
        guard let status = status() else { return false }
        return status.components(separatedBy: .newlines).contains { line in
            line.contains(accountID) && line.contains("key ✅")
        }
    }

    /// 尝试使用已保存密钥增量解密；成功返回缓存目录。
    @discardableResult
    public func decryptIncremental(account: WeChatAccount, log: (String) -> Void = { _ in }) throws -> URL? {
        let result = try run(["decrypt", "--account", account.accountID, "--incremental"], timeout: 600)
        if !result.stdout.isEmpty { log(result.stdout) }
        if !result.succeeded {
            if !result.stderr.isEmpty { log(result.stderr) }
            return nil
        }
        let cache = WeChatAccountLocator.decryptedCacheRoot(accountID: account.accountID)
        guard FileManager.default.fileExists(atPath: cache.appendingPathComponent("message/message_0.db").path) else {
            return nil
        }
        return cache
    }

    /// 通过 wx-cli 获取密钥（scan → extract），依赖 SIP 关闭 + 权限。
    @discardableResult
    public func captureKeyViaWxCli(log: (String) -> Void = { _ in }) -> Bool {
        log("正在尝试内存扫描获取密钥…")
        if let scan = try? run(["key", "scan"], timeout: 60) {
            if !scan.stdout.isEmpty { log(scan.stdout) }
            if !scan.stderr.isEmpty { log(scan.stderr) }
            if scan.succeeded { return true }
        }
        log("内存扫描未成功，尝试 LLDB 捕获…")
        if let extract = try? run(["key", "extract", "--timeout", "120"], timeout: 180) {
            if !extract.stdout.isEmpty { log(extract.stdout) }
            if !extract.stderr.isEmpty { log(extract.stderr) }
            return extract.succeeded
        }
        return false
    }


    @discardableResult
    public func setKey(accountID: String, rawKeyHex: String) -> Bool {
        guard let result = try? run(["key", "set", accountID, rawKeyHex], timeout: 60) else { return false }
        return result.succeeded
    }

    public func extractVoice(mediaDir: URL, serverID: String, output: URL) throws -> Bool {
        let result = try run([
            "media", "extract-voice", "--media-dir", mediaDir.path, serverID, "-o", output.path,
        ], timeout: 60)
        if result.succeeded && FileManager.default.fileExists(atPath: output.path) {
            return true
        }
        if !result.stderr.isEmpty {
            // 去掉可能的敏感路径以外内容保持原样
        }
        return false
    }

    public func decodeImage(input: URL, accountDirectory: URL, output: URL) throws -> URL? {
        let result = try run([
            "decode-image", input.path, "-d", accountDirectory.path, "-o", output.path,
        ], timeout: 60)
        if !result.succeeded && !result.stderr.isEmpty {
            return nil
        }
        let dir = output.deletingLastPathComponent()
        let base = output.deletingPathExtension().lastPathComponent
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.lastPathComponent.hasPrefix(base) }
    }
}
