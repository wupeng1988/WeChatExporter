import Foundation
import FigCore

public struct WeChatAccount: Equatable, Sendable {
    public let accountID: String
    public let accountDirectory: URL
    public let dbStorageDirectory: URL
    public let sourceDBRoot: URL

    public var msgDirectory: URL { accountDirectory.appendingPathComponent("msg", isDirectory: true) }

    public init(accountID: String, accountDirectory: URL, dbStorageDirectory: URL, sourceDBRoot: URL) {
        self.accountID = accountID
        self.accountDirectory = accountDirectory
        self.dbStorageDirectory = dbStorageDirectory
        self.sourceDBRoot = sourceDBRoot
    }
}

public enum WeChatAccountLocator {
    public static func weChatFilesRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["FIG_WECHAT_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let container = home.appendingPathComponent(
            "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files",
            isDirectory: true
        )
        if FileManager.default.fileExists(atPath: container.path) {
            return container
        }
        return home.appendingPathComponent("Documents/xwechat_files", isDirectory: true)
    }

    public static func decryptedCacheRoot(accountID: String) -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Caches/wx-cli/\(accountID)/db_storage", isDirectory: true)
    }

    public static func locateAccounts() -> [WeChatAccount] {
        let root = weChatFilesRoot()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var accounts: [WeChatAccount] = []
        for entry in entries where entry.hasDirectoryPath {
            let name = entry.lastPathComponent
            if name == "all_users" || name == "Backup" { continue }
            let dbRoot = entry.appendingPathComponent("db_storage", isDirectory: true)
            let messageDB = dbRoot.appendingPathComponent("message/message_0.db")
            guard FileManager.default.fileExists(atPath: messageDB.path) else { continue }
            if let resolved = resolveSourceRoot(accountID: name, encryptedDBRoot: dbRoot) {
                accounts.append(WeChatAccount(
                    accountID: name,
                    accountDirectory: entry,
                    dbStorageDirectory: dbRoot,
                    sourceDBRoot: resolved
                ))
            } else {
                accounts.append(WeChatAccount(
                    accountID: name,
                    accountDirectory: entry,
                    dbStorageDirectory: dbRoot,
                    sourceDBRoot: decryptedCacheRoot(accountID: name)
                ))
            }
        }
        return accounts.sorted { $0.accountID < $1.accountID }
    }

    public static func account(accountID: String) -> WeChatAccount? {
        locateAccounts().first { $0.accountID == accountID }
    }

    /// 返回可直接读取的已解密 db_storage 路径；若无则返回 nil。
    public static func resolveSourceRoot(accountID: String, encryptedDBRoot: URL) -> URL? {
        if let override = ProcessInfo.processInfo.environment["FIG_DECRYPTED_SOURCE_DIR"], !override.isEmpty {
            let dir = URL(fileURLWithPath: override, isDirectory: true)
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("message/message_0.db").path) {
                return dir
            }
        }
        let cache = decryptedCacheRoot(accountID: accountID)
        if FileManager.default.fileExists(atPath: cache.appendingPathComponent("message/message_0.db").path) {
            return cache
        }
        // 同步测试/开发辅助：若源目录本身已是明文 SQLite（例如解密后的样本目录），直接使用。
        if isPlaintextSQLite(encryptedDBRoot.appendingPathComponent("message/message_0.db")) {
            return encryptedDBRoot
        }
        return nil
    }

    public static func isPlaintextSQLite(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let header = handle.readData(ofLength: 16)
        return header == Data("SQLite format 3\u{0}".utf8)
    }

    public static func wxCliExecutable() -> URL? {
        if let override = ProcessInfo.processInfo.environment["FIG_WX_CLI"], !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return URL(fileURLWithPath: override)
        }
        if let exe = Bundle.main.executableURL {
            let resource = exe.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/wx-cli")
            if FileManager.default.isExecutableFile(atPath: resource.path) { return resource }
        }
        let candidates = [
            "/Users/adam/devfolder/fig/WeChatExporter/WeChatExporter.app/Contents/Resources/wx-cli",
            "/Applications/WeChatExporter.app/Contents/Resources/wx-cli",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("wx-cli")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    public static func selfUsername(accountID: String) -> String {
        // 账号目录名一般形如 wxid_xxx_8764，去掉末尾的 4 位后缀得到微信原始 wxid。
        guard let idx = accountID.lastIndex(of: "_") else { return accountID }
        let prefix = String(accountID[..<idx])
        return prefix.isEmpty ? accountID : prefix
    }
}

extension WeChatAccountLocator {
    /// 从明文 contact.db 查询账号自己的昵称（备注优先）。
    public static func selfNickname(accountID: String, contactDBURL: URL) -> String? {
        guard FileManager.default.fileExists(atPath: contactDBURL.path),
              let db = try? SQLiteDatabase(path: contactDBURL, readOnly: true, create: false) else { return nil }
        defer { db.close() }
        guard (try? db.tableExists("contact")) == true else { return nil }
        let selfUsername = selfUsername(accountID: accountID)
        guard let row = try? db.queryOne(
            "SELECT remark, nick_name FROM contact WHERE username = ?",
            [.text(selfUsername)]
        ) else { return nil }
        for idx in 0..<2 {
            if let v = row.string(idx)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty, v != selfUsername {
                return v
            }
        }
        return nil
    }
}

extension WeChatAccountLocator {
    /// 仅取 contact.nick_name（用于跨账号查询某 wxid 的真实昵称，避免使用对方的备注）。
    public static func nicknameFromContactDB(contactDBURL: URL, username: String) -> String? {
        guard FileManager.default.fileExists(atPath: contactDBURL.path),
              let db = try? SQLiteDatabase(path: contactDBURL, readOnly: true, create: false) else { return nil }
        defer { db.close() }
        guard (try? db.tableExists("contact")) == true else { return nil }
        guard let row = try? db.queryOne(
            "SELECT nick_name FROM contact WHERE username = ?",
            [.text(username)]
        ) else { return nil }
        let value = row.string(0)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (!value.isEmpty && value != username) ? value : nil
    }
}
