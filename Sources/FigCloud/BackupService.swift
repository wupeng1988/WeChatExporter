import Foundation
import FigCore

public struct BackupConfiguration: Sendable {
    public var mode: BackupMode
    public var remoteRoot: String
    public var retentionCount: Int
    public var tempDirectory: URL?
    public var maxRetries: Int
    public var retryBaseDelay: TimeInterval
    public var requireEncryption: Bool

    public init(
        mode: BackupMode = .full,
        remoteRoot: String = ConfigStore.defaultRemoteRoot,
        retentionCount: Int = 7,
        tempDirectory: URL? = nil,
        maxRetries: Int = 3,
        retryBaseDelay: TimeInterval = 2,
        requireEncryption: Bool = false
    ) {
        self.mode = mode
        self.remoteRoot = remoteRoot
        self.retentionCount = max(1, retentionCount)
        self.tempDirectory = tempDirectory
        self.maxRetries = max(1, maxRetries)
        self.retryBaseDelay = retryBaseDelay
        self.requireEncryption = requireEncryption
    }
}

public enum BackupProgress: Sendable {
    case packing(processed: Int64, total: Int64, currentFile: String)
    case uploading(sent: Int64, total: Int64, fileName: String)
    case cleaning
    case done
}

public struct BackupOutcome: Equatable, Sendable {
    public let build: BackupBuildResult
    public let remoteFileID: String
    public let remotePath: String
    public let deletedOldCount: Int
    public let warnings: [String]
}

public final class BackupService {
    public let config: ConfigStore
    public let builder: BackupArchiveBuilder
    private let sleeper: (TimeInterval) -> Void

    public init(config: ConfigStore, builder: BackupArchiveBuilder = BackupArchiveBuilder(), sleeper: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) {
        self.config = config
        self.builder = builder
        self.sleeper = sleeper
    }

    public func backup(
        accountID: String,
        accountDirectory: URL,
        zipPassword: String?,
        databasePassword: String? = nil,
        cloud: CloudDriveClient,
        configuration: BackupConfiguration? = nil,
        progress: ((BackupProgress) -> Void)? = nil,
        log: ((String) -> Void)? = nil
    ) throws -> BackupOutcome {
        let cfg = configuration ?? self.defaultConfiguration()
        if cfg.requireEncryption && (zipPassword?.isEmpty ?? true) {
            throw FigError.cloud("数据目录已开启密码保护，压缩包必须使用 zip 密码加密，请先解锁并提供密码。")
        }
        let remoteFolder = Self.joinRemotePath(cfg.remoteRoot, accountID)
        let tempDir: URL
        if let custom = cfg.tempDirectory {
            tempDir = custom
        } else if let configured = config.string(for: SettingsKey.cloudTempDir), !configured.isEmpty {
            tempDir = URL(fileURLWithPath: configured, isDirectory: true)
        } else {
            // 默认写到数据目录所在卷（外置硬盘场景即写在外部盘）
            tempDir = accountDirectory.appendingPathComponent(".backup-tmp", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var warnings: [String] = []
        log?("开始打包账号 \(accountID)（\(cfg.mode.displayName)）…")
        let zip = try builder.build(
            accountID: accountID,
            accountDirectory: accountDirectory,
            mode: cfg.mode,
            zipPassword: zipPassword,
            databasePassword: databasePassword ?? zipPassword,
            tempDirectory: tempDir
        ) { processed, total, file in
            progress?(.packing(processed: processed, total: total, currentFile: file))
        }
        defer {
            try? FileManager.default.removeItem(at: zip.fileURL)
        }
        log?("打包完成：\(zip.fileName)（\(zip.size) 字节，\(zip.entryCount) 个文件）")

        // 上传（带重试）
        var uploaded: RemoteFile?
        var lastError: Error?
        for attempt in 1...cfg.maxRetries {
            do {
                log?("正在上传 \(zip.fileName)（第 \(attempt)/\(cfg.maxRetries) 次）…")
                uploaded = try cloud.upload(
                    localURL: zip.fileURL,
                    remotePath: remoteFolder,
                    fileName: zip.fileName
                ) { sent, total in
                    progress?(.uploading(sent: sent, total: total, fileName: zip.fileName))
                }
                break
            } catch {
                lastError = error
                log?("上传失败：\(error.localizedDescription)")
                if attempt < cfg.maxRetries {
                    let delay = cfg.retryBaseDelay * pow(2, Double(attempt - 1))
                    if delay > 0 { sleeper(delay) }
                }
            }
        }
        guard let remote = uploaded else {
            throw FigError.cloud("上传失败（已重试 \(cfg.maxRetries) 次）：\(lastError?.localizedDescription ?? "未知错误")")
        }
        log?("上传成功：\(remote.name)")

        // 记录成功并删除临时包（defer 负责）
        let now = Int64(Date().timeIntervalSince1970)
        let record = CloudBackupRecord(
            accountID: accountID,
            fileName: zip.fileName,
            mode: cfg.mode.rawValue,
            size: zip.size,
            sha256: zip.sha256,
            status: "uploaded",
            remotePath: remoteFolder,
            remoteFileID: remote.fileID,
            createdAt: zip.createdAt,
            uploadedAt: now
        )
        _ = try? config.addCloudBackupRecord(record)

        progress?(.cleaning)
        let deleted = cleanOldBackups(
            accountID: accountID,
            remoteFolder: remoteFolder,
            cloud: cloud,
            retentionCount: cfg.retentionCount,
            log: log
        )
        let queueFailures = flushDeleteQueue(accountID: accountID, cloud: cloud, log: log)
        warnings.append(contentsOf: queueFailures)
        progress?(.done)
        return BackupOutcome(
            build: zip,
            remoteFileID: remote.fileID,
            remotePath: remoteFolder,
            deletedOldCount: deleted,
            warnings: warnings
        )
    }

    public func defaultConfiguration() -> BackupConfiguration {
        let modeRaw = config.string(for: SettingsKey.cloudBackupMode) ?? "full"
        let mode = BackupMode(rawValue: modeRaw) ?? .full
        let remoteRoot = config.string(for: SettingsKey.cloudRemoteRoot).flatMap { $0.isEmpty ? nil : $0 } ?? ConfigStore.defaultRemoteRoot
        let retention = max(1, config.int(for: SettingsKey.cloudRetentionCount, default: 7))
        return BackupConfiguration(
            mode: mode,
            remoteRoot: remoteRoot,
            retentionCount: retention,
            requireEncryption: config.bool(for: SettingsKey.dataProtectionEnabled)
        )
    }

    public static func joinRemotePath(_ root: String, _ accountID: String) -> String {
        var r = root.trimmingCharacters(in: .whitespacesAndNewlines)
        if !r.hasPrefix("/") { r = "/" + r }
        while r.count > 1 && r.hasSuffix("/") { r.removeLast() }
        return r == "/" ? "/\(accountID)" : "\(r)/\(accountID)"
    }

    public func backupFilePrefix(accountID: String) -> String {
        "fig-\(BackupNaming.sanitize(accountID))-"
    }

    private func cleanOldBackups(
        accountID: String,
        remoteFolder: String,
        cloud: CloudDriveClient,
        retentionCount: Int,
        log: ((String) -> Void)?
    ) -> Int {
        let prefix = backupFilePrefix(accountID: accountID)
        let files: [RemoteFile]
        do {
            files = try cloud.list(remotePath: remoteFolder)
        } catch {
            log?("获取远端备份列表失败，跳过清理：\(error.localizedDescription)")
            return 0
        }
        let backups = files
            .filter { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".zip") }
            .sorted { $0.name > $1.name }
        guard backups.count > retentionCount else { return 0 }
        var deleted = 0
        for file in backups.dropFirst(retentionCount) {
            do {
                try cloud.delete(fileID: file.fileID)
                deleted += 1
                log?("已删除旧备份：\(file.name)")
            } catch {
                log?("删除旧备份失败（将重试）：\(file.name)：\(error.localizedDescription)")
                try? config.addPendingCloudDelete(
                    accountID: accountID,
                    remotePath: remoteFolder,
                    remoteFileID: file.fileID,
                    fileName: file.name,
                    error: error.localizedDescription
                )
            }
        }
        return deleted
    }

    @discardableResult
    public func flushDeleteQueue(accountID: String, cloud: CloudDriveClient, log: ((String) -> Void)? = nil) -> [String] {
        var failures: [String] = []
        for item in config.pendingCloudDeletes(accountID: accountID) {
            do {
                if !item.remoteFileID.isEmpty {
                    try cloud.delete(fileID: item.remoteFileID)
                } else {
                    throw CloudClientError.failed("缺少 remote_file_id，无法删除 \(item.fileName)")
                }
                try? config.removePendingCloudDelete(id: item.id)
                log?("已重试删除旧备份：\(item.fileName)")
            } catch {
                try? config.markPendingCloudDeleteFailed(id: item.id, error: error.localizedDescription)
                failures.append("删除旧备份失败：\(item.fileName)")
            }
        }
        return failures
    }
}
