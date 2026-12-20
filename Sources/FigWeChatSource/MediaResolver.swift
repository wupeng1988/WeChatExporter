import CryptoKit
import Foundation
import ImageIO
import FigCore

public final class MediaResolver {
    public let account: WeChatAccount
    public let sourceRoot: URL
    public let wxCli: WxCliTool?
    private let fileManager: FileManager
    private let media: MediaStore
    private var fileNameIndexCache: [String: URL]?
    private var allIndexedFiles: [URL] = []
    private var attachDatFilesCache: [String: [URL]] = [:]
    private var videoFilesCache: [URL]?
    private var hardlinkDB: SQLiteDatabase?
    private var dir2Names: [Int64: String]?

    public init(account: WeChatAccount, sourceRoot: URL, mediaStore: MediaStore, wxCli: WxCliTool? = WxCliTool(), fileManager: FileManager = .default) {
        self.account = account
        self.sourceRoot = sourceRoot
        self.media = mediaStore
        self.wxCli = wxCli
        self.fileManager = fileManager
    }

    deinit {
        hardlinkDB?.close()
    }

    /// 解析并归档一批附件；不抛错，无法解析的附件标记为 missing/error。
    public func resolve(attachments: [Attachment], message: SourceMessageRow) -> [Attachment] {
        var result: [Attachment] = []
        let tmpDir = fileManager.temporaryDirectory.appendingPathComponent("fig-media-\(UUID().uuidString)", isDirectory: true)
        try? fileManager.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: tmpDir) }
        let media = self.media
        for var attachment in attachments {
            do {
                switch attachment.kind {
                case "image":
                    try resolveImage(&attachment, message: message, media: media, tmpDir: tmpDir)
                    result.append(attachment)
                case "video":
                    var extras: [Attachment] = []
                    try resolveVideo(&attachment, message: message, media: media, extras: &extras)
                    result.append(attachment)
                    result.append(contentsOf: extras)
                case "voice":
                    try resolveVoice(&attachment, serverID: message.serverID, media: media, tmpDir: tmpDir)
                    result.append(attachment)
                case "file":
                    try resolveFile(&attachment, media: media)
                    result.append(attachment)
                case "sticker":
                    try resolveSticker(&attachment, media: media)
                    result.append(attachment)
                default:
                    attachment.status = "missing"
                    result.append(attachment)
                }
            } catch {
                attachment.status = "error"
                result.append(attachment)
            }
        }
        return result
    }

    /// 清空媒体文件索引缓存（重试缺失附件前调用，以便发现新下载的文件）。
    public func refreshIndexes() {
        fileNameIndexCache = nil
        allIndexedFiles = []
        attachDatFilesCache = [:]
        videoFilesCache = nil
        dir2Names = nil
        hardlinkDB?.close()
        hardlinkDB = nil
    }

    // MARK: - Image

    private func resolveImage(_ attachment: inout Attachment, message: SourceMessageRow, media: MediaStore, tmpDir: URL) throws {
        guard let md5 = extraString(attachment.extraJSON, key: "md5"), !md5.isEmpty else {
            attachment.status = "missing"
            return
        }
        let expectedLength = expectedImageLength(attachment)
        let existingThumbValid: Bool = {
            guard attachment.status == "thumb", let rel = attachment.storedRelPath else { return false }
            return Self.sniffImageMime(url: media.url(for: rel)) != nil
        }()
        if let source = findImageFile(md5: md5, expectedLength: expectedLength, createTime: message.createTime, conversationUsername: message.conversationUsername) {
            var candidate = attachment
            candidate.sourceRelPath = relativeToAccount(source)
            if try decodeAndStoreImage(source: source, attachment: &candidate, media: media, tmpDir: tmpDir) {
                candidate.status = "present"
                attachment = candidate
                return
            }
        }
        // 已有有效缩略图时，本轮找不到完整图就保持原缩略图，避免每次同步重复解码缩略图
        if existingThumbValid {
            return
        }
        // 完整图片不可用/解码失败时，尝试使用微信本地缩略图（*_t.dat）
        let thumbLength = expectedImageThumbLength(attachment)
        if let thumb = findImageThumbFile(md5: md5, expectedLength: thumbLength, createTime: message.createTime, conversationUsername: message.conversationUsername) {
            var candidate = attachment
            candidate.sourceRelPath = relativeToAccount(thumb)
            if try decodeAndStoreImage(source: thumb, attachment: &candidate, media: media, tmpDir: tmpDir) {
                candidate.status = "thumb"
                attachment = candidate
                return
            }
        }
        attachment.status = "missing"
    }

    private func decodeAndStoreImage(source: URL, attachment: inout Attachment, media: MediaStore, tmpDir: URL) throws -> Bool {
        var decoded = source
        if source.pathExtension.lowercased() == "dat" {
            guard let tool = wxCli else { return false }
            let outBase = tmpDir.appendingPathComponent(UUID().uuidString)
            guard let out = try tool.decodeImage(input: source, accountDirectory: account.accountDirectory, output: outBase) else {
                return false
            }
            if Self.sniffImageMime(url: out) != nil {
                decoded = out
            } else if let converted = convertRawHEVCToImage(out, tmpDir: tmpDir) {
                decoded = converted
            } else {
                return false
            }
        }
        guard Self.sniffImageMime(url: decoded) != nil else { return false }
        let stored = try media.storeFile(at: decoded)
        attachment.sha256 = stored.sha256
        attachment.storedRelPath = stored.relativePath
        attachment.size = stored.size
        let ext = decoded.pathExtension.lowercased()
        attachment.mime = Self.sniffImageMime(url: decoded) ?? Self.mimeType(for: ext, defaultKind: "image")
        return true
    }

    private func convertRawHEVCToImage(_ input: URL, tmpDir: URL) -> URL? {
        let env = ProcessRunner.augmentedEnvironment()
        var ffmpegPath = env["FFMPEG_PATH"]
        if ffmpegPath == nil || ffmpegPath?.isEmpty == true {
            let candidates = [
                "\(NSHomeDirectory())/.local/bin/ffmpeg",
                "/opt/homebrew/bin/ffmpeg",
                "/usr/local/bin/ffmpeg",
                "\(NSHomeDirectory())/anaconda3/bin/ffmpeg",
            ]
            ffmpegPath = candidates.first { fileManager.isExecutableFile(atPath: $0) }
        }
        guard let ffmpegPath else { return nil }
        let out = tmpDir.appendingPathComponent("\(UUID().uuidString).png")
        guard let result = try? ProcessRunner.run(
            executable: URL(fileURLWithPath: ffmpegPath),
            arguments: ["-y", "-f", "hevc", "-i", input.path, "-frames:v", "1", "-update", "1", out.path],
            timeout: 120
        ), result.succeeded, Self.sniffImageMime(url: out) != nil else {
            return nil
        }
        return out
    }

    private func findImageFile(md5: String, expectedLength: Int64? = nil, createTime: Int64 = 0, conversationUsername: String = "") -> URL? {
        if let db = hardlinkDatabase(),
           let row = try? db.queryOne(
               "SELECT file_name, dir1, dir2 FROM image_hardlink_info_v4 WHERE md5 = ? COLLATE NOCASE LIMIT 1",
               [.text(md5)]
           ) {
            let fileName = row.stringValue(0)
            let dir1 = row.int64(1)
            let dir2 = row.int64(2)
            let names = dir2NameMap()
            if let dir1Name = names[dir1], let dir2Name = names[dir2] {
                // 微信目录结构：msg/attach/<dir1(会话hash)>/<dir2(年月)>/Img/<file_name>
                let candidate = account.msgDirectory
                    .appendingPathComponent("attach")
                    .appendingPathComponent(dir1Name)
                    .appendingPathComponent(dir2Name)
                    .appendingPathComponent("Img")
                    .appendingPathComponent(fileName)
                if fileManager.fileExists(atPath: candidate.path) { return candidate }
            }
            if let found = findInFileIndex(fileName: fileName) { return found }
        }
        if let found = findInFileIndex(fileName: "\(md5).dat") { return found }
        if let found = findInFileIndex(fileName: "\(md5)_h.dat") ?? findInFileIndex(fileName: "\(md5)_t.dat") { return found }

        // 回退：部分已下载图片未写入 hardlink.db，文件名也不是 md5；
        // 微信 V2 .dat 文件大小 = 明文 length + 31，可据此在会话 attach 目录中匹配。
        if let expectedLength, expectedLength > 0 {
            let files = fullDatFiles(conversationUsername: conversationUsername)
            let targetSizes: [Int64] = [expectedLength + 31, expectedLength, expectedLength + 15]
            for target in targetSizes {
                let matches = files.filter { fileSize($0) == target }
                if !matches.isEmpty {
                    if createTime > 0 {
                        return matches.min { abs(modificationTime($0) - createTime) < abs(modificationTime($1) - createTime) }
                    }
                    return matches.sorted { modificationTime($0) > modificationTime($1) }.first
                }
            }
            // 宽松匹配：在 [expected, expected+64] 范围内取最接近的
            let approx = files.filter { let s = fileSize($0); return s >= expectedLength && s <= expectedLength + 64 }
            if let best = approx.min(by: { abs(fileSize($0) - expectedLength) < abs(fileSize($1) - expectedLength) }) {
                return best
            }
        }
        return nil
    }

    private func attachmentAttrs(_ attachment: Attachment) -> (top: [String: Any], attrs: [String: Any]) {
        guard let data = attachment.extraJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([:], [:]) }
        let attrs = (obj["attrs"] as? [String: Any]) ?? [:]
        return (obj, attrs)
    }

    private func positiveInt(_ value: Any?) -> Int64? {
        if let s = value as? String, let v = Int64(s), v > 0 { return v }
        if let n = value as? NSNumber, n.int64Value > 0 { return n.int64Value }
        return nil
    }

    private func expectedImageLength(_ attachment: Attachment) -> Int64? {
        let (top, attrs) = attachmentAttrs(attachment)
        // 优先使用消息 XML 中的 length（旧数据 attachment.size 可能是此前错误解析出的裸 HEVC 大小）
        if let v = positiveInt(attrs["length"]) { return v }
        if let v = positiveInt(top["length"]) { return v }
        if let v = positiveInt(attrs["tplength"]) { return v }
        if let v = positiveInt(top["tplength"]) { return v }
        if attachment.size > 0 { return attachment.size }
        return nil
    }

    private func expectedImageThumbLength(_ attachment: Attachment) -> Int64? {
        let (top, attrs) = attachmentAttrs(attachment)
        if let v = positiveInt(attrs["cdnthumblength"]) { return v }
        if let v = positiveInt(top["cdnthumblength"]) { return v }
        if let v = positiveInt(attrs["tpthumblength"]) { return v }
        if let v = positiveInt(top["tpthumblength"]) { return v }
        return nil
    }

    private func findImageThumbFile(md5: String, expectedLength: Int64?, createTime: Int64, conversationUsername: String) -> URL? {
        if let hardlink = hardlinkDatabase(),
           let row = try? hardlink.queryOne("SELECT file_name, dir1, dir2 FROM image_hardlink_info_v4 WHERE md5 = ? COLLATE NOCASE LIMIT 1", [.text(md5)]) {
            let fileName = row.stringValue(0)
            let stem = (fileName as NSString).deletingPathExtension
            let thumbName = stem + "_t.dat"
            let names = dir2NameMap()
            if let dir1Name = names[row.int64(1)], let dir2Name = names[row.int64(2)] {
                let candidate = account.msgDirectory
                    .appendingPathComponent("attach")
                    .appendingPathComponent(dir1Name)
                    .appendingPathComponent(dir2Name)
                    .appendingPathComponent("Img")
                    .appendingPathComponent(thumbName)
                if fileManager.fileExists(atPath: candidate.path) { return candidate }
            }
            if let found = findInFileIndex(fileName: thumbName) { return found }
        }
        if let found = findInFileIndex(fileName: "\(md5)_t.dat") { return found }
        guard let expectedLength, expectedLength > 0 else { return nil }
        let thumbs = thumbDatFiles(conversationUsername: conversationUsername)
        let targetSizes: [Int64] = [expectedLength + 31, expectedLength, expectedLength + 15]
        for target in targetSizes {
            let matches = thumbs.filter { fileSize($0) == target }
            if !matches.isEmpty {
                if createTime > 0 {
                    return matches.min { abs(modificationTime($0) - createTime) < abs(modificationTime($1) - createTime) }
                }
                return matches.sorted { modificationTime($0) > modificationTime($1) }.first
            }
        }
        return nil
    }

    private func thumbDatFiles(conversationUsername: String) -> [URL] {
        var key = "thumb:all"
        var root = account.msgDirectory.appendingPathComponent("attach", isDirectory: true)
        if !conversationUsername.isEmpty {
            let digest = Insecure.MD5.hash(data: Data(conversationUsername.utf8)).map { String(format: "%02x", $0) }.joined()
            let dir = root.appendingPathComponent(digest, isDirectory: true)
            if fileManager.fileExists(atPath: dir.path) {
                key = "thumb:\(digest)"
                root = dir
            }
        }
        if let cached = attachDatFilesCache[key] { return cached }
        var files: [URL] = []
        if let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let name = url.lastPathComponent.lowercased()
                guard name.hasSuffix("_t.dat") else { continue }
                if url.path.contains("/Img/") || url.path.lowercased().contains("/img/") {
                    files.append(url)
                }
            }
        }
        attachDatFilesCache[key] = files
        return files
    }

    private func fullDatFiles(conversationUsername: String) -> [URL] {
        var key = "all"
        var root = account.msgDirectory.appendingPathComponent("attach", isDirectory: true)
        if !conversationUsername.isEmpty {
            let digest = Insecure.MD5.hash(data: Data(conversationUsername.utf8)).map { String(format: "%02x", $0) }.joined()
            let dir = root.appendingPathComponent(digest, isDirectory: true)
            if fileManager.fileExists(atPath: dir.path) {
                key = digest
                root = dir
            }
        }
        if let cached = attachDatFilesCache[key] { return cached }
        var files: [URL] = []
        if let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let name = url.lastPathComponent.lowercased()
                guard name.hasSuffix(".dat"), !name.hasSuffix("_t.dat"), !name.hasSuffix("_h.dat") else { continue }
                if url.path.contains("/Img/") || url.path.lowercased().contains("/img/") {
                    files.append(url)
                }
            }
        }
        attachDatFilesCache[key] = files
        return files
    }

    private func fileSize(_ url: URL) -> Int64 {
        ((try? fileManager.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }

    private func modificationTime(_ url: URL) -> Int64 {
        ((try? fileManager.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date).map { Int64($0.timeIntervalSince1970) } ?? 0
    }

    private func hardlinkDatabase() -> SQLiteDatabase? {
        if let hardlinkDB { return hardlinkDB }
        let candidates = [
            sourceRoot.appendingPathComponent("hardlink/hardlink.db"),
            account.dbStorageDirectory.appendingPathComponent("hardlink/hardlink.db"),
        ]
        for url in candidates where fileManager.fileExists(atPath: url.path) {
            if let db = try? SQLiteDatabase(path: url, readOnly: true, create: false) {
                hardlinkDB = db
                return db
            }
        }
        return nil
    }

    private func dir2NameMap() -> [Int64: String] {
        if let dir2Names { return dir2Names }
        var map: [Int64: String] = [:]
        if let db = hardlinkDatabase(),
           let rows = try? db.query("SELECT rowid, username FROM dir2id") {
            for row in rows {
                map[row.int64(0)] = row.stringValue(1)
            }
        }
        dir2Names = map
        return map
    }

    // MARK: - Video

    private func resolveVideo(_ attachment: inout Attachment, message: SourceMessageRow, media: MediaStore, extras: inout [Attachment]) throws {
        let md5 = extraString(attachment.extraJSON, key: "md5") ?? ""
        let existingLength: Int64? = attachment.size > 0 ? attachment.size : nil
        let expectedLength = existingLength ?? expectedVideoLength(attachment)
        let source = findVideoFile(md5: md5, expectedLength: expectedLength, createTime: message.createTime)
        guard let source else {
            attachment.status = "missing"
            return
        }
        attachment.sourceRelPath = relativeToAccount(source)
        let stored = try media.storeFile(at: source)
        attachment.sha256 = stored.sha256
        attachment.storedRelPath = stored.relativePath
        attachment.size = stored.size
        attachment.mime = Self.sniffVideoMime(url: source) ?? "video/mp4"
        attachment.status = "present"
        let stem = source.deletingPathExtension().lastPathComponent
        if let thumb = findInFileIndex(fileName: "\(stem).jpg") ?? findInFileIndex(fileName: "\(stem)_thumb.jpg") ?? findInFileIndex(fileName: "\(md5).jpg") ?? findInFileIndex(fileName: "\(md5)_thumb.jpg") {
            let thumbStored = try media.storeFile(at: thumb)
            var thumbAttachment = Attachment(
                role: "thumb", kind: "image", sha256: thumbStored.sha256,
                storedRelPath: thumbStored.relativePath, size: thumbStored.size,
                mime: Self.mimeType(for: thumb.pathExtension.lowercased(), defaultKind: "image"),
                originalName: thumb.lastPathComponent,
                sourceRelPath: relativeToAccount(thumb),
                status: "present"
            )
            if let dims = Self.imageDimensions(at: thumb) {
                thumbAttachment.width = dims.width
                thumbAttachment.height = dims.height
            }
            extras.append(thumbAttachment)
        }
    }

    private func expectedVideoLength(_ attachment: Attachment) -> Int64? {
        let (top, attrs) = attachmentAttrs(attachment)
        if let v = positiveInt(attrs["length"]) { return v }
        if let v = positiveInt(top["length"]) { return v }
        if let v = positiveInt(attrs["rawlength"]) { return v }
        if let v = positiveInt(top["rawlength"]) { return v }
        if attachment.size > 0 { return attachment.size }
        return nil
    }

    private func videoFiles() -> [URL] {
        if let videoFilesCache { return videoFilesCache }
        var files: [URL] = []
        let root = account.msgDirectory.appendingPathComponent("video", isDirectory: true)
        if let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                if url.pathExtension.lowercased() == "mp4" { files.append(url) }
            }
        }
        videoFilesCache = files
        return files
    }

    private func findVideoFile(md5: String, expectedLength: Int64?, createTime: Int64) -> URL? {
        if !md5.isEmpty {
            if let direct = findInFileIndex(fileName: "\(md5).mp4") ?? findInFileIndex(fileName: "\(md5)_raw.mp4") {
                return direct
            }
        }
        guard let expectedLength, expectedLength > 0 else { return nil }
        let all = videoFiles()
        // 优先匹配普通 .mp4（按 XML length 大小），其次 _raw.mp4
        let normal = all.filter { !$0.lastPathComponent.lowercased().hasSuffix("_raw.mp4") }
        let raw = all.filter { $0.lastPathComponent.lowercased().hasSuffix("_raw.mp4") }
        for pool in [normal, raw] {
            let matches = pool.filter { fileSize($0) == expectedLength }
            if !matches.isEmpty {
                if createTime > 0 {
                    return matches.min { abs(modificationTime($0) - createTime) < abs(modificationTime($1) - createTime) }
                }
                return matches.sorted { modificationTime($0) > modificationTime($1) }.first
            }
        }
        return nil
    }

    private static func sniffVideoMime(url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 12)) ?? Data()
        if data.count >= 8, data[4] == 0x66, data[5] == 0x74, data[6] == 0x79, data[7] == 0x70 { return "video/mp4" }
        return nil
    }

    // MARK: - Voice

    private func resolveVoice(_ attachment: inout Attachment, serverID: String, media: MediaStore, tmpDir: URL) throws {
        guard !serverID.isEmpty, let tool = wxCli else {
            attachment.status = "missing"
            return
        }
        let mediaDir = sourceRoot.appendingPathComponent("message", isDirectory: true)
        guard fileManager.fileExists(atPath: mediaDir.appendingPathComponent("media_0.db").path) else {
            attachment.status = "missing"
            return
        }
        let out = tmpDir.appendingPathComponent("\(UUID().uuidString).mp3")
        guard try tool.extractVoice(mediaDir: mediaDir, serverID: serverID, output: out) else {
            attachment.status = "missing"
            return
        }
        let stored = try media.storeFile(at: out)
        attachment.sha256 = stored.sha256
        attachment.storedRelPath = stored.relativePath
        attachment.size = stored.size
        attachment.mime = "audio/mpeg"
        attachment.status = "present"
        attachment.sourceRelPath = "voice:\(serverID)"
    }

    // MARK: - File / sticker

    private func resolveFile(_ attachment: inout Attachment, media: MediaStore) throws {
        let name = attachment.originalName
        var source: URL?
        if !name.isEmpty {
            source = findFileForAttachment(name: name, size: attachment.size)
        }
        if source == nil, let md5 = extraString(attachment.extraJSON, key: "md5"), !md5.isEmpty {
            source = findInFileIndex(fileName: md5)
        }
        guard let source else {
            attachment.status = "missing"
            return
        }
        attachment.sourceRelPath = relativeToAccount(source)
        let stored = try media.storeFile(at: source)
        attachment.sha256 = stored.sha256
        attachment.storedRelPath = stored.relativePath
        attachment.size = stored.size
        attachment.mime = Self.mimeType(for: source.pathExtension.lowercased(), defaultKind: "file")
        attachment.status = "present"
    }

    private func resolveSticker(_ attachment: inout Attachment, media: MediaStore) throws {
        guard let md5 = extraString(attachment.extraJSON, key: "md5"), !md5.isEmpty else {
            attachment.status = "missing"
            return
        }
        guard let source = findInFileIndex(fileName: "\(md5).gif")
            ?? findInFileIndex(fileName: "\(md5).png")
            ?? findInFileIndex(fileName: "\(md5).jpg")
            ?? findInFileIndex(fileName: md5) else {
            attachment.status = "missing"
            return
        }
        attachment.sourceRelPath = relativeToAccount(source)
        let stored = try media.storeFile(at: source)
        attachment.sha256 = stored.sha256
        attachment.storedRelPath = stored.relativePath
        attachment.size = stored.size
        attachment.mime = Self.mimeType(for: source.pathExtension.lowercased(), defaultKind: "image")
        attachment.status = "present"
    }

    // MARK: - File index

    private func findInFileIndex(fileName: String) -> URL? {
        let key = fileName.lowercased()
        return fileIndex()[key]
    }

    private func fileIndex() -> [String: URL] {
        if let fileNameIndexCache { return fileNameIndexCache }
        var index: [String: URL] = [:]
        var files: [URL] = []
        let msgDir = account.msgDirectory
        guard fileManager.fileExists(atPath: msgDir.path),
              let enumerator = fileManager.enumerator(
                  at: msgDir,
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else {
            fileNameIndexCache = index
            return index
        }
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            files.append(url)
            let lower = url.lastPathComponent.lowercased()
            if lower.hasSuffix(".dat") || lower.hasSuffix(".db") || lower.hasSuffix(".db-wal") || lower.hasSuffix(".db-shm") {
                // 仍然索引文件名，便于按 md5.dat 查找
            }
            if index[lower] == nil {
                index[lower] = url
            }
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            if index[stem] == nil {
                index[stem] = url
            }
        }
        fileNameIndexCache = index
        allIndexedFiles = files
        return index
    }

    /// 按原始文件名 + 大小匹配文件；处理微信重复下载产生的 "name(1).ext" 重名文件。
    private func findFileForAttachment(name: String, size: Int64) -> URL? {
        _ = fileIndex()
        if let exact = findInFileIndex(fileName: name) {
            if size <= 0 || fileSize(exact) == size { return exact }
        }
        let ns = name as NSString
        let stem = ns.deletingPathExtension.lowercased()
        let ext = ns.pathExtension.lowercased()
        var candidates: [URL] = []
        for url in allIndexedFiles {
            let fname = url.lastPathComponent
            let lower = fname.lowercased()
            if !ext.isEmpty && !lower.hasSuffix("." + ext) { continue }
            let fstem = (fname as NSString).deletingPathExtension.lowercased()
            let nameMatches = fstem == stem || isDuplicateSuffixName(fstem, stem: stem)
            guard nameMatches else { continue }
            if size > 0 {
                if fileSize(url) == size { candidates.append(url) }
            } else {
                candidates.append(url)
            }
        }
        if candidates.isEmpty && size > 0 {
            // 最后尝试仅按文件名前缀 + 大小匹配（部分后缀格式不一致）
            for url in allIndexedFiles {
                let lower = url.lastPathComponent.lowercased()
                if lower.hasPrefix(stem) && (ext.isEmpty || lower.hasSuffix("." + ext)) && fileSize(url) == size {
                    candidates.append(url)
                }
            }
        }
        return candidates.sorted { modificationTime($0) > modificationTime($1) }.first
    }

    private func isDuplicateSuffixName(_ candidateStem: String, stem: String) -> Bool {
        guard candidateStem.hasPrefix(stem) else { return false }
        let suffix = String(candidateStem.dropFirst(stem.count)).trimmingCharacters(in: .whitespaces)
        guard suffix.hasPrefix("("), suffix.hasSuffix(")") else { return false }
        let inner = suffix.dropFirst().dropLast()
        return Int(inner) != nil
    }

    private func relativeToAccount(_ url: URL) -> String {
        let prefix = account.accountDirectory.path + "/"
        if url.path.hasPrefix(prefix) {
            return String(url.path.dropFirst(prefix.count))
        }
        return url.path
    }

    private func extraString(_ json: String, key: String) -> String? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let s = obj[key] as? String { return s }
        if let n = obj[key] as? NSNumber { return n.stringValue }
        return nil
    }

    public static func mimeType(for ext: String, defaultKind: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "silk": return "audio/silk"
        case "pdf": return "application/pdf"
        case "zip": return "application/zip"
        case "txt": return "text/plain"
        case "json": return "application/json"
        case "html", "htm": return "text/html"
        default:
            switch defaultKind {
            case "image": return "application/octet-stream"
            case "video": return "video/mp4"
            case "voice": return "audio/mpeg"
            default: return "application/octet-stream"
            }
        }
    }

    public static func sniffImageMime(url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 16)) ?? Data()
        return sniffImageMime(data: data)
    }

    public static func sniffImageMime(data: Data) -> String? {
        let b = [UInt8](data)
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if b.count >= 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 { return "image/gif" }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return "image/webp" }
        if b.count >= 8, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 { return "image/heic" }
        if b.starts(with: [0x42, 0x4D]) { return "image/bmp" }
        return nil
    }

    public static func imageDimensions(at url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (w, h)
    }
}
