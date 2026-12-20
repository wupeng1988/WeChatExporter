import Foundation

public struct Conversation: Equatable, Sendable {
    public let id: Int64
    public let username: String
    public let kind: String
    public var displayName: String
    public var remark: String
    public var nickName: String
    public var avatarSha256: String?
    public var lastTimestamp: Int64
    public var sortTimestamp: Int64
    public var summary: String
    public var sourceType: Int64
    public var included: Bool
    public var extraJSON: String
    public let createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: Int64,
        username: String,
        kind: String,
        displayName: String = "",
        remark: String = "",
        nickName: String = "",
        avatarSha256: String? = nil,
        lastTimestamp: Int64 = 0,
        sortTimestamp: Int64 = 0,
        summary: String = "",
        sourceType: Int64 = 0,
        included: Bool = true,
        extraJSON: String = "{}",
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0
    ) {
        self.id = id
        self.username = username
        self.kind = kind
        self.displayName = displayName
        self.remark = remark
        self.nickName = nickName
        self.avatarSha256 = avatarSha256
        self.lastTimestamp = lastTimestamp
        self.sortTimestamp = sortTimestamp
        self.summary = summary
        self.sourceType = sourceType
        self.included = included
        self.extraJSON = extraJSON
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct Attachment: Equatable, Sendable {
    public var id: Int64?
    public var messageId: Int64?
    public var role: String
    public var kind: String
    public var sha256: String?
    public var storedRelPath: String?
    public var size: Int64
    public var mime: String
    public var originalName: String
    public var sourceRelPath: String
    public var width: Int?
    public var height: Int?
    public var durationMs: Int?
    public var status: String
    public var transcription: String
    public var ocrText: String
    public var extraJSON: String
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: Int64? = nil,
        messageId: Int64? = nil,
        role: String = "main",
        kind: String,
        sha256: String? = nil,
        storedRelPath: String? = nil,
        size: Int64 = 0,
        mime: String = "",
        originalName: String = "",
        sourceRelPath: String = "",
        width: Int? = nil,
        height: Int? = nil,
        durationMs: Int? = nil,
        status: String = "pending",
        transcription: String = "",
        ocrText: String = "",
        extraJSON: String = "{}",
        createdAt: Int64 = 0,
        updatedAt: Int64 = 0
    ) {
        self.id = id
        self.messageId = messageId
        self.role = role
        self.kind = kind
        self.sha256 = sha256
        self.storedRelPath = storedRelPath
        self.size = size
        self.mime = mime
        self.originalName = originalName
        self.sourceRelPath = sourceRelPath
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.status = status
        self.transcription = transcription
        self.ocrText = ocrText
        self.extraJSON = extraJSON
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct StoredMessage: Equatable, Sendable {
    public let id: Int64
    public let conversationId: Int64
    public let sourceMessageId: Int64
    public let serverId: String
    public let sortSeq: Int64
    public let localId: Int64
    public let createTime: Int64
    public let senderUsername: String
    public let direction: String
    public let typeRaw: Int64
    public let typeBase: Int64
    public let subtype: Int64
    public let category: String
    public let payloadJSON: String
    public let searchText: String
    public let status: String
    public let parserVersion: Int
    public let sourcePresent: Bool
    public let attachments: [Attachment]

    public init(
        id: Int64,
        conversationId: Int64,
        sourceMessageId: Int64,
        serverId: String,
        sortSeq: Int64,
        localId: Int64,
        createTime: Int64,
        senderUsername: String,
        direction: String,
        typeRaw: Int64,
        typeBase: Int64,
        subtype: Int64,
        category: String,
        payloadJSON: String,
        searchText: String,
        status: String,
        parserVersion: Int,
        sourcePresent: Bool,
        attachments: [Attachment] = []
    ) {
        self.id = id
        self.conversationId = conversationId
        self.sourceMessageId = sourceMessageId
        self.serverId = serverId
        self.sortSeq = sortSeq
        self.localId = localId
        self.createTime = createTime
        self.senderUsername = senderUsername
        self.direction = direction
        self.typeRaw = typeRaw
        self.typeBase = typeBase
        self.subtype = subtype
        self.category = category
        self.payloadJSON = payloadJSON
        self.searchText = searchText
        self.status = status
        self.parserVersion = parserVersion
        self.sourcePresent = sourcePresent
        self.attachments = attachments
    }
}

public struct RawSourceMessage: Equatable, Sendable {
    public let sourceDB: String
    public let sourceTable: String
    public let localID: Int64
    public let serverID: String
    public let sortSeq: Int64
    public let createTime: Int64
    public let rawType: Int64
    public let rawStatus: Int64
    public let rawUploadStatus: Int64
    public let rawDownloadStatus: Int64
    public let contentText: String?
    public let contentBlob: Data?
    public let compressContent: Data?
    public let packedInfo: Data?
    public let rawSource: String?
    public let extraJSON: String
    public let contentHash: String

    public init(
        sourceDB: String,
        sourceTable: String,
        localID: Int64,
        serverID: String = "",
        sortSeq: Int64 = 0,
        createTime: Int64 = 0,
        rawType: Int64 = 0,
        rawStatus: Int64 = 0,
        rawUploadStatus: Int64 = 0,
        rawDownloadStatus: Int64 = 0,
        contentText: String? = nil,
        contentBlob: Data? = nil,
        compressContent: Data? = nil,
        packedInfo: Data? = nil,
        rawSource: String? = nil,
        extraJSON: String = "{}",
        contentHash: String = ""
    ) {
        self.sourceDB = sourceDB
        self.sourceTable = sourceTable
        self.localID = localID
        self.serverID = serverID
        self.sortSeq = sortSeq
        self.createTime = createTime
        self.rawType = rawType
        self.rawStatus = rawStatus
        self.rawUploadStatus = rawUploadStatus
        self.rawDownloadStatus = rawDownloadStatus
        self.contentText = contentText
        self.contentBlob = contentBlob
        self.compressContent = compressContent
        self.packedInfo = packedInfo
        self.rawSource = rawSource
        self.extraJSON = extraJSON
        self.contentHash = contentHash
    }
}

public struct DecodedMessage: Equatable, Sendable {
    public var category: String
    public var typeBase: Int64
    public var subtype: Int64
    public var senderUsername: String
    public var direction: String
    public var payloadJSON: String
    public var searchText: String
    public var status: String
    public var parserVersion: Int
    public var attachments: [Attachment]

    public init(
        category: String,
        typeBase: Int64,
        subtype: Int64 = 0,
        senderUsername: String = "",
        direction: String = "unknown",
        payloadJSON: String = "{}",
        searchText: String = "",
        status: String = "ok",
        parserVersion: Int = ParserVersion.current,
        attachments: [Attachment] = []
    ) {
        self.category = category
        self.typeBase = typeBase
        self.subtype = subtype
        self.senderUsername = senderUsername
        self.direction = direction
        self.payloadJSON = payloadJSON
        self.searchText = searchText
        self.status = status
        self.parserVersion = parserVersion
        self.attachments = attachments
    }
}

public struct SyncCursor: Equatable, Sendable {
    public var conversationID: Int64
    public var lastSortSeq: Int64
    public var lastLocalID: Int64
    public var lastSyncedAt: Int64
    public var lastSourceDB: String
    public var backfillDone: Bool
    public var error: String

    public init(conversationID: Int64, lastSortSeq: Int64 = 0, lastLocalID: Int64 = 0, lastSyncedAt: Int64 = 0, lastSourceDB: String = "", backfillDone: Bool = false, error: String = "") {
        self.conversationID = conversationID
        self.lastSortSeq = lastSortSeq
        self.lastLocalID = lastLocalID
        self.lastSyncedAt = lastSyncedAt
        self.lastSourceDB = lastSourceDB
        self.backfillDone = backfillDone
        self.error = error
    }
}
