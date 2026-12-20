import Foundation
import FigCore
import FigWeChatSource

public enum SourcePreparer {
    /// 返回可读取的已解密 db_storage 目录。
    /// 密钥获取顺序：
    /// 1. 已有可用密钥（无论 SIP 状态）：直接增量解密；
    /// 2. SIP 关闭：尝试 wx-cli（内存扫描 / LLDB），失败回退临时副本；
    /// 3. SIP 开启（或以上失败）：默认使用临时微信副本方式。
    public static func prepareSourceRoot(
        for account: WeChatAccount,
        wxCli: WxCliTool? = WxCliTool(),
        log: @escaping (String) -> Void = { _ in }
    ) async throws -> URL {
        if let override = ProcessInfo.processInfo.environment["FIG_DECRYPTED_SOURCE_DIR"], !override.isEmpty {
            let dir = URL(fileURLWithPath: override, isDirectory: true)
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("message/message_0.db").path) {
                return dir
            }
        }
        if WeChatAccountLocator.isPlaintextSQLite(account.dbStorageDirectory.appendingPathComponent("message/message_0.db")) {
            return account.dbStorageDirectory
        }

        // 1) 已有密钥：直接增量解密（最常见路径，无需重新抓密钥或重启微信）
        if let tool = wxCli, tool.hasKey(accountID: account.accountID) {
            log("检测到账号 \(account.accountID) 的已保存密钥，正在增量解密微信数据库…")
            if let cache = try? tool.decryptIncremental(account: account, log: log) {
                return cache
            }
            log("使用已保存密钥解密失败，将重新获取密钥…")
        }

        let sipEnabled = SIPStatus.isEnabled()
        log(sipEnabled ? "检测到 SIP 已开启：使用临时微信副本抓取密钥。" : "检测到 SIP 已关闭：优先尝试 wx-cli / LLDB 获取密钥。")

        // 2) SIP 关闭：wx-cli / LLDB 优先
        if !sipEnabled, let tool = wxCli {
            log("正在尝试通过 wx-cli（内存扫描 / LLDB）获取密钥…")
            _ = tool.captureKeyViaWxCli(log: log)
            if tool.hasKey(accountID: account.accountID),
               let cache = try? tool.decryptIncremental(account: account, log: log) {
                return cache
            }
            log("wx-cli / LLDB 方式获取密钥失败，回退到临时微信副本方式…")
        }

        // 3) 临时副本方式（SIP 开启默认；或 SIP 关闭时失败回退）
        let rawKey = try await TempCopyKeyCaptureService.capture(dbRoot: account.dbStorageDirectory, log: log)
        try? KeychainStore.setData(rawKey, account: "wechat-key-\(account.accountID)")
        if let tool = wxCli {
            let hex = rawKey.map { String(format: "%02x", $0) }.joined()
            if tool.setKey(accountID: account.accountID, rawKeyHex: hex) {
                log("已把捕获到的密钥写入 wx-cli。")
            } else {
                log("警告：写入 wx-cli 密钥失败，将继续尝试解密。")
            }
            if let cache = try? tool.decryptIncremental(account: account, log: log) {
                return cache
            }
        }
        let cache = WeChatAccountLocator.decryptedCacheRoot(accountID: account.accountID)
        if WeChatAccountLocator.isPlaintextSQLite(cache.appendingPathComponent("message/message_0.db")) {
            return cache
        }
        throw FigError.sourceUnavailable(
            "已捕获密钥但无法解密微信数据库。请确认 wx-cli 可用且账号数据完整。"
        )
    }
}
