import Foundation

public enum AccountEncryption {
    public static let plaintextHeader = Data("SQLite format 3\u{0}".utf8)

    public static func isEncrypted(databaseURL: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: databaseURL) else { return false }
        defer { try? handle.close() }
        let header = handle.readData(ofLength: 16)
        guard header.count == 16 else { return false }
        return header != plaintextHeader
    }

    /// 将明文账号数据库迁移为 SQLCipher 加密数据库；成功后原文件被替换。
    public static func encryptDatabase(at databaseURL: URL, password: String) throws {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        guard !isEncrypted(databaseURL: databaseURL) else { return }
        let tempURL = databaseURL.deletingLastPathComponent().appendingPathComponent(".fig-encrypt-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let db = try SQLiteDatabase(path: databaseURL, readOnly: false, create: true)
        defer { db.close() }
        let escapedPassword = password.replacingOccurrences(of: "'", with: "''")
        let escapedTemp = tempURL.path.replacingOccurrences(of: "'", with: "''")
        try db.executeScript("""
        ATTACH DATABASE '\(escapedTemp)' AS encrypted KEY '\(escapedPassword)';
        SELECT sqlcipher_export('encrypted');
        DETACH DATABASE encrypted;
        """)
        db.close()
        try replaceDatabase(at: databaseURL, with: tempURL)
    }

    /// 将加密账号数据库迁移回明文数据库；成功后原文件被替换。
    public static func decryptDatabase(at databaseURL: URL, password: String) throws {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { return }
        guard isEncrypted(databaseURL: databaseURL) else { return }
        let tempURL = databaseURL.deletingLastPathComponent().appendingPathComponent(".fig-decrypt-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let db = try SQLiteDatabase(path: databaseURL, readOnly: false, create: true, password: password)
        let escapedTemp = tempURL.path.replacingOccurrences(of: "'", with: "''")
        try db.executeScript("""
        ATTACH DATABASE '\(escapedTemp)' AS plaintext KEY '';
        SELECT sqlcipher_export('plaintext');
        DETACH DATABASE plaintext;
        """)
        db.close()
        try replaceDatabase(at: databaseURL, with: tempURL)
    }

    private static func replaceDatabase(at databaseURL: URL, with tempURL: URL) throws {
        let fm = FileManager.default
        let dir = databaseURL.deletingLastPathComponent()
        let base = databaseURL.lastPathComponent
        for suffix in ["-wal", "-shm"] {
            try? fm.removeItem(at: dir.appendingPathComponent(base + suffix))
        }
        // 先备份原文件以支持失败回滚
        let backup = dir.appendingPathComponent(".fig-orig-\(UUID().uuidString).db")
        try fm.moveItem(at: databaseURL, to: backup)
        do {
            try fm.moveItem(at: tempURL, to: databaseURL)
            try? fm.removeItem(at: backup)
        } catch {
            try? fm.moveItem(at: backup, to: databaseURL)
            throw error
        }
    }
}

extension AccountEncryption {
    /// 修改已有加密数据库的密码（SQLCipher PRAGMA rekey）。
    public static func rekeyDatabase(at databaseURL: URL, oldPassword: String, newPassword: String) throws {
        guard FileManager.default.fileExists(atPath: databaseURL.path) else { throw FigError.notFound("数据库不存在") }
        guard isEncrypted(databaseURL: databaseURL) else { throw FigError.crypto("数据库尚未加密") }
        let db = try SQLiteDatabase(path: databaseURL, readOnly: false, create: true, password: oldPassword)
        let escaped = newPassword.replacingOccurrences(of: "'", with: "''")
        try db.execute("PRAGMA rekey = '\(escaped)'")
        db.close()
        // 验证新密码可打开
        let verify = try SQLiteDatabase(path: databaseURL, readOnly: false, create: true, password: newPassword)
        _ = try verify.queryOne("SELECT count(*) FROM sqlite_master")
        verify.close()
    }
}
