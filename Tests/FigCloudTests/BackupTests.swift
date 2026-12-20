import Foundation
import Testing
@testable import FigCloud
@testable import FigCore

typealias FigAttachment = FigCore.Attachment

private func tempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func runProcess(_ exe: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let out = Pipe(); let err = Pipe()
    p.standardOutput = out; p.standardError = err
    do { try p.run() } catch { return (-1, "\(error)") }
    p.waitUntilExit()
    let o = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let e = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return (p.terminationStatus, o + e)
}

private func makeAccountWithData(root: URL) throws -> (accountDir: URL, store: ArchiveStore) {
    let accountDir = root.appendingPathComponent("accounts/wxid_test_1234", isDirectory: true)
    let store = try ArchiveStore(accountID: "wxid_test_1234", accountDirectory: accountDir)
    let convID = try store.upsertConversation(username: "wxid_friend", kind: "friend", displayName: "好友", lastTimestamp: 1000, sortTimestamp: 1000)
    let raw = RawSourceMessage(sourceDB: "message_0.db", sourceTable: "Msg_x", localID: 1, serverID: "1", sortSeq: 1000, createTime: 1000, rawType: 1, contentText: "你好", contentHash: "h1")
    let (sid, _) = try store.upsertSourceMessage(conversationID: convID, raw: raw)
    _ = try store.upsertMessage(conversationID: convID, sourceMessageID: sid, raw: raw, decoded: DecodedMessage(category: "text", typeBase: 1, senderUsername: "wxid_friend", direction: "incoming", payloadJSON: #"{"v":1,"text":"你好"}"#, searchText: "你好"))
    let media = try store.media.storeData(Data("media-content".utf8), ext: "bin")
    // 创建一些应排除的文件/目录
    try FileManager.default.createDirectory(at: accountDir.appendingPathComponent("thumbs"), withIntermediateDirectories: true)
    try Data("thumb".utf8).write(to: accountDir.appendingPathComponent("thumbs/a.jpg"))
    try Data("lock".utf8).write(to: accountDir.appendingPathComponent(".fig-lock"))
    try Data("ds".utf8).write(to: accountDir.appendingPathComponent(".DS_Store"))
    _ = media
    return (accountDir, store)
}

final class MockCloudClient: CloudDriveClient {
    var files: [RemoteFile] = []
    var uploadFailuresRemaining = 0
    var deleteFailures: Set<String> = []
    var uploadCalls = 0
    var deleteCalls = 0
    var lastUploadRemotePath = ""
    var listError: Error?
    private var nextID = 1

    func ensureFolder(_ remotePath: String) throws -> String { "folder-\(remotePath)" }

    func upload(localURL: URL, remotePath: String, fileName: String, progress: ((Int64, Int64) -> Void)?) throws -> RemoteFile {
        uploadCalls += 1
        if uploadFailuresRemaining > 0 {
            uploadFailuresRemaining -= 1
            throw CloudClientError.rateLimited("429")
        }
        lastUploadRemotePath = remotePath
        let size = ((try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
        let file = RemoteFile(fileID: "remote-\(nextID)-\(fileName)", name: fileName, size: size, path: remotePath + "/" + fileName, type: "file")
        nextID += 1
        files.append(file)
        progress?(size, size)
        return file
    }

    func list(remotePath: String) throws -> [RemoteFile] {
        if let listError { throw listError }
        return files
    }

    func delete(fileID: String) throws {
        deleteCalls += 1
        if deleteFailures.contains(fileID) {
            throw CloudClientError.failed("simulated delete failure")
        }
        files.removeAll { $0.fileID == fileID }
    }
}

@Test func backupArchiveBuilderFullAndDbOnly() throws {
    let dir = try tempDir("fig-backup-builder")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (accountDir, store) = try makeAccountWithData(root: dir)
    let mediaPath = try #require(try store.media.attachmentsForTest())
    _ = mediaPath
    try store.db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    store.db.close()
    try Data("wal".utf8).write(to: accountDir.appendingPathComponent("fig.db-wal"))

    let builder = BackupArchiveBuilder()
    let full = try builder.build(accountID: "wxid_test_1234", accountDirectory: accountDir, mode: .full, zipPassword: nil, tempDirectory: dir.appendingPathComponent("tmp"), date: Date(timeIntervalSince1970: 1_705_000_000))
    #expect(full.fileName.hasPrefix("fig-wxid_test_1234-"))
    #expect(full.fileName.hasSuffix(".zip"))
    #expect(full.size > 0)
    #expect(!full.sha256.isEmpty)
    #expect(!full.encrypted)

    let outFull = dir.appendingPathComponent("out-full")
    let (st, out) = runProcess("/usr/bin/unzip", ["-q", full.fileURL.path, "-d", outFull.path])
    #expect(st == 0, "unzip failed: \(out)")
    #expect(FileManager.default.fileExists(atPath: outFull.appendingPathComponent("fig.db").path))
    #expect(!FileManager.default.fileExists(atPath: outFull.appendingPathComponent("thumbs/a.jpg").path))
    #expect(!FileManager.default.fileExists(atPath: outFull.appendingPathComponent("fig.db-wal").path))
    #expect(!FileManager.default.fileExists(atPath: outFull.appendingPathComponent(".fig-lock").path))
    #expect(!FileManager.default.fileExists(atPath: outFull.appendingPathComponent(".DS_Store").path))
    // 媒体文件存在
    let extractedFiles = try FileManager.default.subpathsOfDirectory(atPath: outFull.path)
    #expect(extractedFiles.contains { $0.hasPrefix("media/") })
    // 解压出的 fig.db 有效
    let db = try SQLiteDatabase(path: outFull.appendingPathComponent("fig.db"), readOnly: false, create: false)
    #expect(try db.tableExists("message"))
    #expect(try db.queryOne("SELECT COUNT(*) FROM message")?.int64(0) == 1)
    db.close()

    let dbOnly = try builder.build(accountID: "wxid_test_1234", accountDirectory: accountDir, mode: .db, zipPassword: nil, tempDirectory: dir.appendingPathComponent("tmp"), date: Date(timeIntervalSince1970: 1_705_000_100))
    let outDB = dir.appendingPathComponent("out-db")
    let (st2, out2) = runProcess("/usr/bin/unzip", ["-q", dbOnly.fileURL.path, "-d", outDB.path])
    #expect(st2 == 0, "unzip failed: \(out2)")
    let dbFiles = try FileManager.default.subpathsOfDirectory(atPath: outDB.path).filter { !$0.hasSuffix("/") }
    #expect(dbFiles == ["fig.db"])

    // 加密 zip
    let enc = try builder.build(accountID: "wxid_test_1234", accountDirectory: accountDir, mode: .db, zipPassword: "secret123", tempDirectory: dir.appendingPathComponent("tmp"), date: Date(timeIntervalSince1970: 1_705_000_200))
    #expect(enc.encrypted)
    let outEnc = dir.appendingPathComponent("out-enc")
    try FileManager.default.createDirectory(at: outEnc, withIntermediateDirectories: true)
    let (st3, out3) = runProcess("/usr/bin/bsdtar", ["-xf", enc.fileURL.path, "-C", outEnc.path, "--passphrase", "secret123"])
    #expect(st3 == 0, "bsdtar failed: \(out3)")
    #expect(FileManager.default.fileExists(atPath: outEnc.appendingPathComponent("fig.db").path))
}

private extension MediaStore {
    func attachmentsForTest() throws -> String? {
        "ok"
    }
}

@Test func backupServiceUploadsRecordsAndCleansTemp() throws {
    let dir = try tempDir("fig-backup-svc")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (accountDir, store) = try makeAccountWithData(root: dir)
    store.db.close()
    let paths = FigPaths(appSupport: dir.appendingPathComponent("support"))
    let config = try ConfigStore(paths: paths)
    let cloud = MockCloudClient()
    // 预置 8 个旧备份
    for i in 1...8 {
        cloud.files.append(RemoteFile(fileID: "old-\(i)", name: String(format: "fig-wxid_test_1234-2024010%d-000000.zip", i), size: 10, path: "/fig-backups/wxid_test_1234", type: "file"))
    }
    let service = BackupService(config: config, sleeper: { _ in })
    var events: [String] = []
    let outcome = try service.backup(
        accountID: "wxid_test_1234",
        accountDirectory: accountDir,
        zipPassword: nil,
        cloud: cloud,
        configuration: BackupConfiguration(mode: .db, remoteRoot: "/fig-backups", retentionCount: 7, retryBaseDelay: 0),
        progress: { event in
            switch event {
            case .packing: events.append("packing")
            case .uploading: events.append("uploading")
            case .cleaning: events.append("cleaning")
            case .done: events.append("done")
            }
        }
    )
    #expect(outcome.build.mode == .db)
    #expect(outcome.remotePath == "/fig-backups/wxid_test_1234")
    #expect(cloud.lastUploadRemotePath == "/fig-backups/wxid_test_1234")
    #expect(events.contains("packing"))
    #expect(events.contains("uploading"))
    #expect(events.contains("cleaning"))
    #expect(events.contains("done"))
    // 8 old + 1 new = 9 -> keep 7 -> delete 2 oldest
    #expect(cloud.files.count == 7)
    #expect(outcome.deletedOldCount == 2)
    #expect(cloud.files.contains { $0.name.hasPrefix("fig-wxid_test_1234-20240101-") } == false)
    // 临时 zip 已删除
    let leftover = (try? FileManager.default.contentsOfDirectory(atPath: accountDir.appendingPathComponent(".backup-tmp").path)) ?? []
    #expect(leftover.filter { $0.hasSuffix(".zip") }.isEmpty)
    // 记录已写入
    let records = config.cloudBackupRecords(accountID: "wxid_test_1234")
    #expect(records.count == 1)
    #expect(records[0].mode == "db")
    #expect(records[0].status == "uploaded")
}

@Test func backupServiceRetriesUploadAndHandlesFailure() throws {
    let dir = try tempDir("fig-backup-retry")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (accountDir, store) = try makeAccountWithData(root: dir)
    store.db.close()
    let config = try ConfigStore(paths: FigPaths(appSupport: dir.appendingPathComponent("support")))
    let service = BackupService(config: config, sleeper: { _ in })

    let cloud = MockCloudClient()
    cloud.uploadFailuresRemaining = 2
    let result = try service.backup(
        accountID: "wxid_test_1234", accountDirectory: accountDir, zipPassword: nil, cloud: cloud,
        configuration: BackupConfiguration(mode: .db, retentionCount: 7, maxRetries: 3, retryBaseDelay: 0)
    )
    #expect(cloud.uploadCalls == 3)
    #expect(result.build.mode == .db)

    let failCloud = MockCloudClient()
    failCloud.uploadFailuresRemaining = 5
    #expect(throws: Error.self) {
        _ = try service.backup(
            accountID: "wxid_test_1234", accountDirectory: accountDir, zipPassword: nil, cloud: failCloud,
            configuration: BackupConfiguration(mode: .db, retentionCount: 7, maxRetries: 2, retryBaseDelay: 0)
        )
    }
    #expect(failCloud.uploadCalls == 2)
    #expect(config.cloudBackupRecords(accountID: "wxid_test_1234").count == 1) // 只记录成功的一次
}

@Test func backupServiceQueuesDeleteFailuresAndRetriesLater() throws {
    let dir = try tempDir("fig-backup-del")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (accountDir, store) = try makeAccountWithData(root: dir)
    store.db.close()
    let config = try ConfigStore(paths: FigPaths(appSupport: dir.appendingPathComponent("support")))
    let service = BackupService(config: config, sleeper: { _ in })
    let cloud = MockCloudClient()
    for i in 1...8 {
        cloud.files.append(RemoteFile(fileID: "old-\(i)", name: String(format: "fig-wxid_test_1234-2024010%d-000000.zip", i), size: 10, type: "file"))
    }
    cloud.deleteFailures = ["old-1", "old-2"]
    let outcome = try service.backup(
        accountID: "wxid_test_1234", accountDirectory: accountDir, zipPassword: nil, cloud: cloud,
        configuration: BackupConfiguration(mode: .db, retentionCount: 7, retryBaseDelay: 0)
    )
    #expect(outcome.deletedOldCount == 0)
    #expect(config.pendingCloudDeletes(accountID: "wxid_test_1234").count == 2)
    // 之后重试删除
    cloud.deleteFailures = []
    let failures = service.flushDeleteQueue(accountID: "wxid_test_1234", cloud: cloud)
    #expect(failures.isEmpty)
    #expect(config.pendingCloudDeletes(accountID: "wxid_test_1234").isEmpty)
    #expect(cloud.files.count == 7)
}

@Test func backupServiceRequiresZipPasswordWhenProtectionEnabled() throws {
    let dir = try tempDir("fig-backup-pwd")
    defer { try? FileManager.default.removeItem(at: dir) }
    let (accountDir, store) = try makeAccountWithData(root: dir)
    store.db.close()
    let config = try ConfigStore(paths: FigPaths(appSupport: dir.appendingPathComponent("support")))
    let service = BackupService(config: config, sleeper: { _ in })
    let cloud = MockCloudClient()
    #expect(throws: Error.self) {
        _ = try service.backup(
            accountID: "wxid_test_1234", accountDirectory: accountDir, zipPassword: nil, cloud: cloud,
            configuration: BackupConfiguration(mode: .db, requireEncryption: true)
        )
    }
    let ok = try service.backup(
        accountID: "wxid_test_1234", accountDirectory: accountDir, zipPassword: "secret123", cloud: cloud,
        configuration: BackupConfiguration(mode: .db, requireEncryption: true)
    )
    #expect(ok.build.encrypted)
}

@Test func aliyunDriveClientParsesHelperResponsesAndErrors() throws {
    let dir = try tempDir("fig-aliyun-helper")
    defer { try? FileManager.default.removeItem(at: dir) }
    let script = dir.appendingPathComponent("fake_helper.sh")
    let scriptBody = """
    #!/bin/sh
    cmd="$1"; shift
    case "$cmd" in
      ensure-folder) echo '{"file_id":"dir-123"}' ;;
      upload)
        case "$1" in
          *ratelimit*) echo '{"error":"RATE_LIMIT: 429 Too Many Requests"}'; exit 2 ;;
        esac
        echo '{"file_id":"file-9","name":"uploaded.zip","size":123}' ;;
      list)
        case "$1" in
          *auth*) echo '{"error":"token 已失效，请重新登录"}'; exit 1 ;;
        esac
        echo '{"items":[{"file_id":"a","name":"fig-x.zip","type":"file","size":10},{"file_id":"b","name":"dir","type":"folder","size":0}]}' ;;
      delete) echo '{"ok":true}' ;;
    esac
    """
    try scriptBody.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let client = AliyunDriveClient(executable: URL(fileURLWithPath: "/bin/sh"), helper: script, timeout: 10)
    #expect(try client.ensureFolder("/fig-backups/acct") == "dir-123")
    let items = try client.list(remotePath: "/fig-backups/acct")
    #expect(items.count == 2)
    #expect(items[0].fileID == "a")
    #expect(items[0].name == "fig-x.zip")
    #expect(items[1].type == "folder")
    try client.delete(fileID: "a")

    let local = dir.appendingPathComponent("upload.zip")
    try Data("x".utf8).write(to: local)
    let uploaded = try client.upload(localURL: local, remotePath: "/fig-backups/acct", fileName: "upload.zip", progress: nil)
    #expect(uploaded.fileID == "file-9")
    #expect(uploaded.size == 123)

    let rateFile = dir.appendingPathComponent("ratelimit.zip")
    try Data("x".utf8).write(to: rateFile)
    #expect(throws: CloudClientError.self) {
        _ = try client.upload(localURL: rateFile, remotePath: "/r", fileName: "ratelimit.zip", progress: nil)
    }
    #expect(throws: CloudClientError.self) {
        _ = try client.list(remotePath: "/auth")
    }
    #expect(try client.ensureFolder("/fig-backups/acct") == "dir-123")
}

@Test func backupBuilderWithEncryptedDatabaseAndZipPassword() throws {
    let dir = try tempDir("fig-backup-encdb")
    defer { try? FileManager.default.removeItem(at: dir) }
    let accountDir = dir.appendingPathComponent("accounts/wxid_test_1234", isDirectory: true)
    let store = try ArchiveStore(accountID: "wxid_test_1234", accountDirectory: accountDir, password: "dbpass")
    let convID = try store.upsertConversation(username: "wxid_friend", kind: "friend", displayName: "好友")
    let raw = RawSourceMessage(sourceDB: "message_0.db", sourceTable: "Msg_x", localID: 1, sortSeq: 1000, createTime: 1000, rawType: 1, contentText: "秘密", contentHash: "h")
    let (sid, _) = try store.upsertSourceMessage(conversationID: convID, raw: raw)
    _ = try store.upsertMessage(conversationID: convID, sourceMessageID: sid, raw: raw, decoded: DecodedMessage(category: "text", typeBase: 1, senderUsername: "wxid_friend", direction: "incoming", payloadJSON: "{}", searchText: "秘密"))
    store.db.close()

    let builder = BackupArchiveBuilder()
    let result = try builder.build(accountID: "wxid_test_1234", accountDirectory: accountDir, mode: .db, zipPassword: "zippass", databasePassword: "dbpass", tempDirectory: dir.appendingPathComponent("tmp"))
    #expect(result.encrypted)
    let outDir = dir.appendingPathComponent("out")
    try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    let (st, out) = runProcess("/usr/bin/bsdtar", ["-xf", result.fileURL.path, "-C", outDir.path, "--passphrase", "zippass"])
    #expect(st == 0, "bsdtar failed: \(out)")
    let extractedDB = outDir.appendingPathComponent("fig.db")
    #expect(AccountEncryption.isEncrypted(databaseURL: extractedDB))
    let reopened = try ArchiveStore(accountID: "wxid_test_1234", accountDirectory: outDir, password: "dbpass")
    #expect(try reopened.totalMessageCount() == 1)
    #expect(try reopened.search(query: "秘密").count == 1)
    reopened.db.close()
}

private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [AliyunLoginEvent] = []
    func append(_ e: AliyunLoginEvent) { lock.lock(); storage.append(e); lock.unlock() }
    func snapshot() -> [AliyunLoginEvent] { lock.lock(); defer { lock.unlock() }; return storage }
}

@Test func aliyunCheckTokenAndQRLoginSession() async throws {
    let dir = try tempDir("fig-aliyun-qr")
    defer { try? FileManager.default.removeItem(at: dir) }
    let script = dir.appendingPathComponent("fake_qr_helper.sh")
    let body = """
    #!/bin/sh
    cmd="$1"; shift
    case "$cmd" in
      check-token) echo '{"ok":true,"user_name":"user1","nick_name":"测试昵称"}' ;;
      login-qr)
        echo '{"event":"qr","qr_link":"https://example.com/qr-login"}'
        echo '{"event":"waiting"}'
        echo '{"event":"scanned"}'
        echo '{"event":"confirmed","user_name":"user1","nick_name":"测试昵称"}'
        ;;
      *) echo '{"error":"unknown"}' ;;
    esac
    """
    try body.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let client = AliyunDriveClient(executable: URL(fileURLWithPath: "/bin/sh"), helper: script, timeout: 10)
    let info = try client.checkToken()
    #expect(info.userName == "user1")
    #expect(info.nickName == "测试昵称")
    #expect(info.displayName == "测试昵称")

    let session = AliyunQRLoginSession(executable: URL(fileURLWithPath: "/bin/sh"), helper: script)
    let box = EventBox()
    let confirmed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        do {
            try session.start { event in
                box.append(event)
                if case .confirmed = event {
                    continuation.resume(returning: true)
                }
            }
        } catch {
            continuation.resume(returning: false)
        }
    }
    #expect(confirmed)
    let events = box.snapshot()
    #expect(events.contains { if case .qr(let link) = $0 { return link == "https://example.com/qr-login" } else { return false } })
    #expect(events.contains(.waiting))
    #expect(events.contains(.scanned))
    #expect(events.contains { if case .confirmed(let u, let n) = $0 { return u == "user1" && n == "测试昵称" } else { return false } })
}
