import CryptoKit
import Foundation
import FigCore

public struct SourceSession: Equatable, Sendable {
    public let username: String
    public let type: Int64
    public let summary: String
    public let lastTimestamp: Int64
    public let sortTimestamp: Int64
    public let lastMsgType: Int64
    public let lastMsgSubType: Int64
    public let lastMsgSender: String
    public let lastSenderDisplayName: String
    public let unreadCount: Int64
    public let isHidden: Bool
    public let draft: String
}

public struct SourceContact: Equatable, Sendable {
    public let username: String
    public let nickName: String
    public let remark: String
    public let alias: String
    public let localType: Int64
    public let description: String
    public let headImgMD5: String
    public let extraJSON: String

    public var displayName: String {
        if !remark.isEmpty { return remark }
        if !nickName.isEmpty { return nickName }
        return username
    }

    public var kind: String {
        if username.hasSuffix("@chatroom") { return "group" }
        if username.hasPrefix("gh_") { return "official" }
        if username.contains("@openim") { return "openim" }
        return "friend"
    }
}

public struct SourceMessageRow: Equatable, Sendable {
    public let conversationUsername: String
    public let sourceDB: String
    public let sourceTable: String
    public let localID: Int64
    public let serverID: String
    public let sortSeq: Int64
    public let createTime: Int64
    public let rawType: Int64
    public let senderUsername: String
    public let rawStatus: Int64
    public let rawUploadStatus: Int64
    public let rawDownloadStatus: Int64
    public let contentText: String?
    public let contentBlob: Data?
    public let compressContent: Data?
    public let packedInfo: Data?
    public let rawSource: String?
    public let extraJSON: String

    public var contentHash: String {
        var hasher = SHA256()
        hasher.update(data: Data("\(rawType)|\(createTime)|".utf8))
        if let contentText { hasher.update(data: Data(contentText.utf8)) }
        if let contentBlob { hasher.update(data: contentBlob) }
        if let compressContent { hasher.update(data: compressContent) }
        if let packedInfo { hasher.update(data: packedInfo) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public func toRawSourceMessage() -> RawSourceMessage {
        RawSourceMessage(
            sourceDB: sourceDB,
            sourceTable: sourceTable,
            localID: localID,
            serverID: serverID,
            sortSeq: sortSeq,
            createTime: createTime,
            rawType: rawType,
            rawStatus: rawStatus,
            rawUploadStatus: rawUploadStatus,
            rawDownloadStatus: rawDownloadStatus,
            contentText: contentText,
            contentBlob: contentBlob,
            compressContent: compressContent,
            packedInfo: packedInfo,
            rawSource: rawSource,
            extraJSON: extraJSON,
            contentHash: contentHash
        )
    }
}


public struct SourceAvatar: Equatable, Sendable {
    public let username: String
    public let md5: String
    public let data: Data
    public let updateTime: Int64
}

extension SourceMessageRow {
    /// 供解析器升级后从 source_message 原始数据重新解析消息。
    public static func makeForReparse(
        conversationUsername: String,
        senderUsername: String,
        sourceDB: String,
        sourceTable: String,
        localID: Int64,
        serverID: String,
        sortSeq: Int64,
        createTime: Int64,
        rawType: Int64,
        contentText: String?,
        contentBlob: Data?,
        compressContent: Data?,
        packedInfo: Data?,
        rawSource: String?,
        extraJSON: String
    ) -> SourceMessageRow {
        SourceMessageRow(
            conversationUsername: conversationUsername,
            sourceDB: sourceDB, sourceTable: sourceTable, localID: localID,
            serverID: serverID, sortSeq: sortSeq, createTime: createTime,
            rawType: rawType, senderUsername: senderUsername,
            rawStatus: 0, rawUploadStatus: 0, rawDownloadStatus: 0,
            contentText: contentText, contentBlob: contentBlob,
            compressContent: compressContent, packedInfo: packedInfo,
            rawSource: rawSource, extraJSON: extraJSON
        )
    }

    /// 构造仅用于媒体重试解析的最小消息桩（目前语音重试需要 serverID）。
    public static func makeStub(localID: Int64, serverID: String, createTime: Int64, conversationUsername: String = "") -> SourceMessageRow {
        SourceMessageRow(
            conversationUsername: conversationUsername, sourceDB: "", sourceTable: "",
            localID: localID, serverID: serverID, sortSeq: 0, createTime: createTime,
            rawType: 0, senderUsername: "", rawStatus: 0, rawUploadStatus: 0, rawDownloadStatus: 0,
            contentText: nil, contentBlob: nil, compressContent: nil, packedInfo: nil,
            rawSource: nil, extraJSON: "{}"
        )
    }
}

public final class SourceReader {
    public let dbRoot: URL
    private var messageTableIndexCache: [String: [URL]]?
    private var nameMaps: [String: [Int64: String]] = [:]
    private var contactsCache: [SourceContact]?

    public init(dbRoot: URL) {
        self.dbRoot = dbRoot
    }

    public func readAvatars() throws -> [SourceAvatar] {
        let url = dbRoot.appendingPathComponent("head_image/head_image.db")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let db = try SQLiteDatabase(path: url, readOnly: true, create: false)
        defer { db.close() }
        guard try db.tableExists("head_image") else { return [] }
        let rows = try db.query("SELECT username, md5, image_buffer, update_time FROM head_image")
        var result: [SourceAvatar] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            let username = row.stringValue(0)
            guard !username.isEmpty, let data = row.blob(2), !data.isEmpty else { continue }
            result.append(SourceAvatar(
                username: username,
                md5: row.stringValue(1),
                data: data,
                updateTime: row.int64(3)
            ))
        }
        return result
    }

    public func sessionDBURL() -> URL { dbRoot.appendingPathComponent("session/session.db") }
    public func contactDBURL() -> URL { dbRoot.appendingPathComponent("contact/contact.db") }

    // MARK: - Sessions

    public func readSessions() throws -> [SourceSession] {
        let url = sessionDBURL()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw FigError.sourceUnavailable("未找到 session.db: \(url.path)")
        }
        let db = try SQLiteDatabase(path: url, readOnly: true, create: false)
        defer { db.close() }
        guard try db.tableExists("SessionTable") else { return [] }
        let cols = Set(try db.columnNames(table: "SessionTable"))
        func col(_ name: String, _ fallback: String = "''") -> String { cols.contains(name) ? name : fallback }
        let sql = """
        SELECT username, \(col("type", "0")), \(col("summary")), \(col("last_timestamp", "0")),
               \(col("sort_timestamp", "0")), \(col("last_msg_type", "0")), \(col("last_msg_sub_type", "0")),
               \(col("last_msg_sender")), \(col("last_sender_display_name")), \(col("unread_count", "0")),
               \(col("is_hidden", "0")), \(col("draft"))
        FROM SessionTable
        ORDER BY \(col("sort_timestamp", col("last_timestamp", "0"))) DESC
        """
        return try db.query(sql).compactMap { row in
            let username = row.stringValue(0)
            guard !username.isEmpty else { return nil }
            return SourceSession(
                username: username,
                type: row.int64(1),
                summary: Self.cleanText(row.stringValue(2)),
                lastTimestamp: row.int64(3),
                sortTimestamp: row.int64(4),
                lastMsgType: row.int64(5),
                lastMsgSubType: row.int64(6),
                lastMsgSender: row.stringValue(7),
                lastSenderDisplayName: row.stringValue(8),
                unreadCount: row.int64(9),
                isHidden: row.int64(10) != 0,
                draft: row.stringValue(11)
            )
        }
    }

    // MARK: - Contacts

    public func readContacts() throws -> [SourceContact] {
        if let contactsCache { return contactsCache }
        let url = contactDBURL()
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let db = try SQLiteDatabase(path: url, readOnly: true, create: false)
        defer { db.close() }
        guard try db.tableExists("contact") else { return [] }
        let cols = Set(try db.columnNames(table: "contact"))
        func col(_ name: String, _ fallback: String = "''") -> String { cols.contains(name) ? name : fallback }
        let sql = """
        SELECT username, \(col("nick_name")), \(col("remark")), \(col("alias")),
               \(col("local_type", "0")), \(col("description")), \(col("head_img_md5")),
               \(col("remark_quan_pin")), \(col("pin_yin_initial"))
        FROM contact
        """
        let rows = try db.query(sql)
        var result: [SourceContact] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            let username = row.stringValue(0)
            guard !username.isEmpty else { continue }
            let extra = Self.encodeJSON([
                "alias": row.stringValue(3),
                "local_type": row.int64(4),
                "remark_quan_pin": row.stringValue(7),
                "pin_yin_initial": row.stringValue(8),
            ])
            result.append(SourceContact(
                username: username,
                nickName: row.stringValue(1),
                remark: row.stringValue(2),
                alias: row.stringValue(3),
                localType: row.int64(4),
                description: row.stringValue(5),
                headImgMD5: row.stringValue(6),
                extraJSON: extra
            ))
        }
        contactsCache = result
        return result
    }

    // MARK: - Message table index

    public func messageTableIndex() throws -> [String: [URL]] {
        if let cache = messageTableIndexCache { return cache }
        let messageDir = dbRoot.appendingPathComponent("message", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: messageDir, includingPropertiesForKeys: nil)) ?? []
        let dbs = files.filter { $0.pathExtension == "db" && !$0.lastPathComponent.contains("fts") && !$0.lastPathComponent.contains("media_") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var index: [String: [URL]] = [:]
        for file in dbs {
            guard let db = try? SQLiteDatabase(path: file, readOnly: true, create: false) else { continue }
            defer { db.close() }
            let rows = (try? db.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'Msg\\_%' ESCAPE '\\'")) ?? []
            for row in rows {
                let table = row.stringValue(0)
                index[table, default: []].append(file)
            }
        }
        messageTableIndexCache = index
        return index
    }

    public static func tableName(for username: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(username.utf8)).map { String(format: "%02x", $0) }.joined()
        return "Msg_\(digest)"
    }

    public func hasMessageTable(for username: String) -> Bool {
        let table = Self.tableName(for: username)
        return ((try? messageTableIndex())?[table]?.isEmpty == false)
    }

    // MARK: - Messages

    public func readMessages(
        for username: String,
        after cursor: (sortSeq: Int64, localID: Int64)? = nil
    ) throws -> [SourceMessageRow] {
        let table = Self.tableName(for: username)
        let index = try messageTableIndex()
        guard let dbs = index[table], !dbs.isEmpty else { return [] }
        var result: [SourceMessageRow] = []
        for dbURL in dbs {
            result.append(contentsOf: try readMessages(from: dbURL, table: table, conversationUsername: username, after: cursor))
        }
        result.sort { lhs, rhs in
            if lhs.sortSeq != rhs.sortSeq { return lhs.sortSeq < rhs.sortSeq }
            if lhs.sourceDB != rhs.sourceDB { return lhs.sourceDB < rhs.sourceDB }
            return lhs.localID < rhs.localID
        }
        return result
    }

    private func readMessages(
        from dbURL: URL,
        table: String,
        conversationUsername: String,
        after cursor: (sortSeq: Int64, localID: Int64)?
    ) throws -> [SourceMessageRow] {
        let db = try SQLiteDatabase(path: dbURL, readOnly: true, create: false)
        defer { db.close() }
        let cols = Set(try db.columnNames(table: table))
        let nameMap = try name2idMap(db: db, dbURL: dbURL)
        func col(_ name: String, _ fallback: String = "NULL") -> String { cols.contains(name) ? name : fallback }

        let select = """
        SELECT \(col("local_id", "rowid")), \(col("server_id", "0")), \(col("local_type", "0")),
               \(col("sort_seq", "0")), \(col("real_sender_id", "0")), \(col("create_time", "0")),
               \(col("status", "0")), \(col("upload_status", "0")), \(col("download_status", "0")),
               \(col("server_seq", "0")), \(col("origin_source", "0")), \(col("source")),
               \(col("message_content")), \(col("compress_content")), \(col("packed_info_data")),
               \(col("WCDB_CT_message_content", "0"))
        FROM \(table)
        """
        var sql = select
        var params: [SQLiteValue] = []
        if let cursor, cursor.sortSeq > 0 || cursor.localID > 0 {
            sql += " WHERE (sort_seq > ? OR (sort_seq = ? AND local_id > ?))"
            params = [.integer(cursor.sortSeq), .integer(cursor.sortSeq), .integer(cursor.localID)]
        }
        sql += " ORDER BY sort_seq ASC, local_id ASC"

        let rows = try db.query(sql, params)
        var result: [SourceMessageRow] = []
        result.reserveCapacity(rows.count)
        for row in rows {
            let localID = row.int64(0)
            let serverID = row.stringValue(1)
            let rawType = row.int64(2)
            let sortSeq = row.int64(3)
            let realSenderID = row.int64(4)
            let createTime = row.int64(5)
            let status = row.int64(6)
            let uploadStatus = row.int64(7)
            let downloadStatus = row.int64(8)
            let serverSeq = row.int64(9)
            let originSource = row.int64(10)
            let source = row.string(11)
            let contentValue = row.values.count > 12 ? row.values[12] : .null
            let compressValue = row.values.count > 13 ? row.values[13] : .null
            let packedValue = row.values.count > 14 ? row.values[14] : .null
            let ctFlag = row.int64(15)

            let decoded = Self.decodeContent(value: contentValue, compressionFlag: ctFlag)
            var sender = nameMap[realSenderID] ?? ""
            if sender.isEmpty {
                if !conversationUsername.hasSuffix("@chatroom") {
                    sender = conversationUsername
                }
            }
            let extra = Self.encodeJSON([
                "real_sender_id": realSenderID,
                "server_seq": serverSeq,
                "origin_source": originSource,
                "compression_flag": ctFlag,
            ])
            result.append(SourceMessageRow(
                conversationUsername: conversationUsername,
                sourceDB: dbURL.lastPathComponent,
                sourceTable: table,
                localID: localID,
                serverID: serverID,
                sortSeq: sortSeq,
                createTime: createTime,
                rawType: rawType,
                senderUsername: sender,
                rawStatus: status,
                rawUploadStatus: uploadStatus,
                rawDownloadStatus: downloadStatus,
                contentText: decoded.text,
                contentBlob: decoded.blob,
                compressContent: Self.data(from: compressValue),
                packedInfo: Self.data(from: packedValue),
                rawSource: source,
                extraJSON: extra
            ))
        }
        return result
    }

    private func name2idMap(db: SQLiteDatabase, dbURL: URL) throws -> [Int64: String] {
        let key = dbURL.path
        if let cached = nameMaps[key] { return cached }
        guard try db.tableExists("Name2Id") else {
            nameMaps[key] = [:]
            return [:]
        }
        let rows = try db.query("SELECT rowid, user_name FROM Name2Id")
        var map: [Int64: String] = [:]
        for row in rows {
            map[row.int64(0)] = row.stringValue(1)
        }
        nameMaps[key] = map
        return map
    }

    private static func data(from value: SQLiteValue) -> Data? {
        switch value {
        case .blob(let d): return d.isEmpty ? nil : d
        case .text(let s): return s.isEmpty ? nil : Data(s.utf8)
        default: return nil
        }
    }

    private static func decodeContent(value: SQLiteValue, compressionFlag: Int64) -> (text: String?, blob: Data?) {
        switch value {
        case .null:
            return (nil, nil)
        case .text(let s):
            return (s, nil)
        case .integer(let i):
            return (String(i), nil)
        case .real(let d):
            return (String(d), nil)
        case .blob(let data):
            guard !data.isEmpty else { return (nil, nil) }
            if Zstd.isZstdFrame(data) || compressionFlag == 4 {
                if let decompressed = Zstd.decompress(data) {
                    if let text = String(data: decompressed, encoding: .utf8) {
                        return (text, data)
                    }
                    return (nil, data)
                }
            }
            if let text = String(data: data, encoding: .utf8), !text.contains("\u{0}") {
                return (text, nil)
            }
            if let text = String(data: data, encoding: .utf16LittleEndian), !text.contains("\u{0}") {
                return (text, nil)
            }
            return (nil, data)
        }
    }

    private static func cleanText(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func encodeJSON(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}
