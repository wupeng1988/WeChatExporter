import Foundation
import FigCore

public struct HTMLExportOptions: Sendable {
    public var pageSizeLimitBytes: Int
    public var embedImages: Bool
    public var includeMedia: Bool
    public var exportTitle: String?

    public init(pageSizeLimitBytes: Int = 10 * 1024 * 1024, embedImages: Bool = true, includeMedia: Bool = true, exportTitle: String? = nil) {
        self.pageSizeLimitBytes = max(16 * 1024, pageSizeLimitBytes)
        self.embedImages = embedImages
        self.includeMedia = includeMedia
        self.exportTitle = exportTitle
    }
}

public struct ExportedPage: Equatable, Sendable {
    public let conversationID: Int64
    public let conversationName: String
    public let relativePath: String
    public let pageIndex: Int
    public let messageCount: Int
    public let firstTimestamp: Int64
    public let lastTimestamp: Int64
    public let byteSize: Int
}

public struct HTMLExportResult: Equatable, Sendable {
    public let outputDirectory: URL
    public let indexPath: String
    public let pages: [ExportedPage]
    public let totalMessages: Int
    public let warnings: [String]
}

public final class HTMLExporter {
    private let store: ArchiveStore
    private let fileManager = FileManager.default

    public init(store: ArchiveStore) {
        self.store = store
    }

    public func export(
        conversations: [Conversation],
        to outputDirectory: URL,
        options: HTMLExportOptions = HTMLExportOptions(),
        progress: (Int, Int, String) -> Void = { _, _, _ in }
    ) throws -> HTMLExportResult {
        let fm = fileManager
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: outputDirectory.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outputDirectory.appendingPathComponent("files"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outputDirectory.appendingPathComponent("media"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outputDirectory.appendingPathComponent("avatars"), withIntermediateDirectories: true)

        try Self.stylesheet.write(
            to: outputDirectory.appendingPathComponent("assets/style.css"),
            atomically: true,
            encoding: .utf8
        )
        try Self.script.write(
            to: outputDirectory.appendingPathComponent("assets/app.js"),
            atomically: true,
            encoding: .utf8
        )

        var state = ExportState(outputDirectory: outputDirectory, options: options)
        var pages: [ExportedPage] = []
        var indexSections: [String] = []
        var totalMessages = 0
        let totalCount = conversations.reduce(0) { $0 + ((try? store.messageCount(conversationID: $1.id)) ?? 0) }
        var processed = 0

        for conversation in conversations {
            let messages = try store.allMessages(conversationID: conversation.id)
            totalMessages += messages.count
            let slug = Self.slug(for: conversation)
            let convDir = outputDirectory.appendingPathComponent("conv/\(slug)", isDirectory: true)
            try fm.createDirectory(at: convDir, withIntermediateDirectories: true)

            var rendered: [(message: StoredMessage, html: String)] = []
            rendered.reserveCapacity(messages.count)
            for message in messages {
                processed += 1
                if processed % 50 == 0 {
                    progress(processed, max(totalCount, 1), "正在渲染：\(conversation.displayName)")
                }
                let html = try renderMessage(message, conversation: conversation, state: &state, rootPrefix: "../../")
                rendered.append((message, html))
            }

            let chunks = Self.paginate(rendered: rendered, limit: options.pageSizeLimitBytes, baseOverhead: Self.pageOverheadBytes)
            var convPages: [ExportedPage] = []
            for (offset, chunk) in chunks.enumerated() {
                let pageIndex = offset + 1
                let totalPages = chunks.count
                let fileName = String(format: "part-%04d.html", pageIndex)
                let relative = "conv/\(slug)/\(fileName)"
                let prevHref: String? = pageIndex > 1 ? String(format: "part-%04d.html", pageIndex - 1) : nil
                let nextHref: String? = pageIndex < totalPages ? String(format: "part-%04d.html", pageIndex + 1) : nil
                let html = Self.pageHTML(
                    conversation: conversation,
                    messages: chunk.map { $0.message },
                    renderedMessages: chunk.map { $0.html },
                    pageIndex: pageIndex,
                    totalPages: totalPages,
                    prevHref: prevHref,
                    nextHref: nextHref,
                    rootPrefix: "../../"
                )
                let data = Data(html.utf8)
                try data.write(to: convDir.appendingPathComponent(fileName), options: .atomic)
                if data.count > options.pageSizeLimitBytes {
                    state.warnings.append("页面 \(relative) 大小 \(data.count) 字节，超过单页上限 \(options.pageSizeLimitBytes)（单条消息不拆分）")
                }
                let page = ExportedPage(
                    conversationID: conversation.id,
                    conversationName: conversation.displayName,
                    relativePath: relative,
                    pageIndex: pageIndex,
                    messageCount: chunk.count,
                    firstTimestamp: chunk.first?.message.createTime ?? 0,
                    lastTimestamp: chunk.last?.message.createTime ?? 0,
                    byteSize: data.count
                )
                convPages.append(page)
                pages.append(page)
            }
            indexSections.append(Self.indexSectionHTML(
                conversation: conversation,
                pages: convPages,
                rootPrefix: ""
            ))
            progress(processed, max(totalCount, 1), "已导出：\(conversation.displayName)")
        }

        let indexHTML = Self.indexHTML(title: options.exportTitle ?? "微信聊天记录导出", sections: indexSections, totalMessages: totalMessages, totalPages: pages.count)
        let indexURL = outputDirectory.appendingPathComponent("index.html")
        try Data(indexHTML.utf8).write(to: indexURL, options: .atomic)

        let manifest = Self.manifestJSON(pages: pages, totalMessages: totalMessages)
        try Data(manifest.utf8).write(to: outputDirectory.appendingPathComponent("manifest.json"), options: .atomic)

        return HTMLExportResult(
            outputDirectory: outputDirectory,
            indexPath: "index.html",
            pages: pages,
            totalMessages: totalMessages,
            warnings: state.warnings
        )
    }

    // MARK: - State

    private struct ExportState {
        let outputDirectory: URL
        let options: HTMLExportOptions
        var copiedFiles: [String: String] = [:]   // source relative path / sha -> export relative path
        var copiedAvatars: Set<String> = []
        var fileNamesUsed: Set<String> = []
        var warnings: [String] = []
    }

    // MARK: - Message rendering

    private func renderMessage(_ message: StoredMessage, conversation: Conversation, state: inout ExportState, rootPrefix: String) throws -> String {
        let payload = Self.decodeJSON(message.payloadJSON)
        let body: String
        switch message.category {
        case MessageCategory.text:
            body = Self.escape((payload["text"] as? String) ?? message.searchText).replacingOccurrences(of: "\n", with: "<br>")
        case MessageCategory.image:
            body = renderImage(message, state: &state, rootPrefix: rootPrefix)
        case MessageCategory.voice:
            body = renderVoice(message, payload: payload, state: &state, rootPrefix: rootPrefix)
        case MessageCategory.video:
            body = renderVideo(message, state: &state, rootPrefix: rootPrefix)
        case MessageCategory.file:
            body = renderFile(message, payload: payload, state: &state, rootPrefix: rootPrefix)
        case MessageCategory.sticker:
            body = renderSticker(message, state: &state, rootPrefix: rootPrefix)
        case MessageCategory.link:
            body = renderLink(payload)
        case MessageCategory.card:
            body = renderCard(payload)
        case MessageCategory.call:
            body = "📞 通话"
        case MessageCategory.revoke:
            body = Self.escape((payload["text"] as? String) ?? "撤回了一条消息")
        case MessageCategory.system:
            body = Self.escape((payload["text"] as? String) ?? message.searchText)
        default:
            let preview = (payload["raw_preview"] as? String) ?? ""
            body = "<span class=\"muted\">[未知消息类型 \(message.typeRaw)]</span>" + (preview.isEmpty ? "" : "<pre class=\"raw\">\(Self.escape(preview))</pre>")
        }

        let sender: String
        if message.direction == "outgoing" {
            sender = "我"
        } else if message.senderUsername.isEmpty || message.direction == "system" {
            sender = "系统"
        } else {
            sender = displayName(for: message.senderUsername, conversation: conversation)
        }
        let time = Self.formatTime(message.createTime)
        let cls = message.direction == "outgoing" ? "outgoing" : (message.direction == "system" ? "system" : "incoming")
        let avatarHTML: String
        if message.direction == "system" {
            avatarHTML = ""
        } else {
            let sha = (try? store.avatarSha(for: message.senderUsername)) ?? (message.senderUsername == conversation.username ? conversation.avatarSha256 : nil)
            avatarHTML = avatarElement(username: message.senderUsername, displayName: sender, sha: sha, rootPrefix: rootPrefix, state: &state)
        }
        return """
        <article class="msg \(cls)" id="m-\(message.id)" data-mid="\(message.id)" data-cat="\(Self.escape(message.category))">
          \(avatarHTML)
          <div class="msg-content">
            <div class="meta"><span class="sender">\(Self.escape(sender))</span><time>\(Self.escape(time))</time></div>
            <div class="bubble">\(body)</div>
          </div>
        </article>
        """
    }

    private func avatarElement(username: String, displayName: String, sha: String?, rootPrefix: String, state: inout ExportState) -> String {
        let fm = fileManager
        if let sha, !sha.isEmpty {
            let source = store.media.url(for: MediaStore.relativePath(hash: sha, ext: "jpg"))
            if fm.fileExists(atPath: source.path) {
                let rel = "avatars/\(sha).jpg"
                let dest = state.outputDirectory.appendingPathComponent(rel)
                if !state.copiedAvatars.contains(sha) {
                    try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: dest.path) {
                        try? fm.copyItem(at: source, to: dest)
                    }
                    state.copiedAvatars.insert(sha)
                }
                if fm.fileExists(atPath: dest.path) {
                    return "<img class=\"avatar\" src=\"\(rootPrefix)\(rel)\" alt=\"\(Self.escape(displayName))\">"
                }
            }
        }
        let palette = ["#4f8ef7", "#34c759", "#ff9500", "#af52de", "#ff2d55", "#5ac8fa", "#5856d6", "#a2845e"]
        var hash = 0
        for b in username.utf8 { hash = (hash &* 31 &+ Int(b)) & 0x7FFFFFFF }
        let color = palette[hash % palette.count]
        let initial = String(displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
        return "<div class=\"avatar avatar-fallback\" style=\"background:\(color)\">\(Self.escape(initial.isEmpty ? "?" : initial))</div>"
    }

    private func renderImage(_ message: StoredMessage, state: inout ExportState, rootPrefix: String) -> String {
        guard state.options.includeMedia else { return "<div class=\"missing\">[图片未包含]</div>" }
        guard let attachment = message.attachments.first(where: { $0.kind == "image" && ($0.status == "present" || $0.status == "thumb") && $0.storedRelPath != nil }) else {
            return "<div class=\"missing\">[图片不可用]</div>"
        }
        let url = store.media.url(for: attachment.storedRelPath!)
        guard let data = try? Data(contentsOf: url) else {
            return "<div class=\"missing\">[图片不可用]</div>"
        }
        if state.options.embedImages {
            let mime: String
            if attachment.mime.hasPrefix("image/") { mime = attachment.mime }
            else { mime = Self.sniffImageMime(data) ?? "image/jpeg" }
            let base64 = data.base64EncodedString()
            let sizeAttrs = attachment.width.map { " width=\"\($0)\"" } ?? ""
            return "<img class=\"msg-image\" alt=\"图片\" src=\"data:\(mime);base64,\(base64)\"\(sizeAttrs)>"
        }
        let copied = try? copyToExport(url: url, sha: attachment.sha256, originalName: "image.\(url.pathExtension)", folder: "media", state: &state)
        if let copied {
            return "<img class=\"msg-image\" alt=\"图片\" src=\"\(rootPrefix)\(copied)\">"
        }
        return "<div class=\"missing\">[图片不可用]</div>"
    }

    private func renderVoice(_ message: StoredMessage, payload: [String: Any], state: inout ExportState, rootPrefix: String) -> String {
        guard let attachment = message.attachments.first(where: { $0.kind == "voice" && $0.status == "present" && $0.storedRelPath != nil }) else {
            return "<div class=\"missing\">[语音不可用]</div>"
        }
        var parts: [String] = []
        if !attachment.transcription.isEmpty {
            parts.append("<div class=\"transcript\">\(Self.escape(attachment.transcription))</div>")
        }
        let url = store.media.url(for: attachment.storedRelPath!)
        if state.options.includeMedia,
           let copied = try? copyToExport(url: url, sha: attachment.sha256, originalName: "voice.\(url.pathExtension)", folder: "media", state: &state) {
            parts.append("<audio controls preload=\"metadata\" src=\"\(rootPrefix)\(copied)\"></audio>")
            parts.append("<div><a href=\"\(rootPrefix)\(copied)\" download>下载语音</a></div>")
        } else {
            parts.append("<div class=\"missing\">[语音文件未包含]</div>")
        }
        return parts.joined(separator: "\n")
    }

    private func renderVideo(_ message: StoredMessage, state: inout ExportState, rootPrefix: String) -> String {
        guard let attachment = message.attachments.first(where: { $0.kind == "video" && $0.status == "present" && $0.storedRelPath != nil }) else {
            return "<div class=\"missing\">[视频不可用]</div>"
        }
        let url = store.media.url(for: attachment.storedRelPath!)
        if state.options.includeMedia,
           let copied = try? copyToExport(url: url, sha: attachment.sha256, originalName: "video.\(url.pathExtension)", folder: "media", state: &state) {
            var poster = ""
            if let thumb = message.attachments.first(where: { $0.role == "thumb" && $0.status == "present" && $0.storedRelPath != nil }),
               let data = try? Data(contentsOf: store.media.url(for: thumb.storedRelPath!)) {
                let mime = thumb.mime.isEmpty ? "image/jpeg" : thumb.mime
                poster = " poster=\"data:\(mime);base64,\(data.base64EncodedString())\""
            }
            return """
            <video controls preload="metadata"\(poster) src="\(rootPrefix)\(copied)"></video>
            <div><a href="\(rootPrefix)\(copied)" download>下载视频</a></div>
            """
        }
        return "<div class=\"missing\">[视频文件未包含]</div>"
    }

    private func renderFile(_ message: StoredMessage, payload: [String: Any], state: inout ExportState, rootPrefix: String) -> String {
        let title = (payload["title"] as? String) ?? ""
        let fallbackName = title.isEmpty ? "文件" : title
        guard let attachment = message.attachments.first(where: { $0.kind == "file" }), attachment.status == "present",
              let rel = attachment.storedRelPath else {
            return "<div class=\"file-card missing\">📄 \(Self.escape(fallbackName)) <span class=\"muted\">[文件不可用]</span></div>"
        }
        let url = store.media.url(for: rel)
        let name = attachment.originalName.isEmpty ? fallbackName : attachment.originalName
        if let copied = try? copyToExport(url: url, sha: attachment.sha256, originalName: name, folder: "files", state: &state) {
            let sizeText = attachment.size > 0 ? " <span class=\"muted\">(\(Self.formatBytes(attachment.size)))</span>" : ""
            return "<div class=\"file-card\">📄 <a href=\"\(rootPrefix)\(copied)\" download>\(Self.escape(name))</a>\(sizeText)</div>"
        }
        return "<div class=\"file-card missing\">📄 \(Self.escape(name)) <span class=\"muted\">[文件导出失败]</span></div>"
    }

    private func renderSticker(_ message: StoredMessage, state: inout ExportState, rootPrefix: String) -> String {
        guard let attachment = message.attachments.first(where: { $0.kind == "sticker" && ($0.status == "present" || $0.status == "thumb") && $0.storedRelPath != nil }),
              let data = try? Data(contentsOf: store.media.url(for: attachment.storedRelPath!)) else {
            return "<div class=\"missing\">[动画表情不可用]</div>"
        }
        let mime = attachment.mime.isEmpty ? "image/gif" : attachment.mime
        return "<img class=\"msg-sticker\" alt=\"动画表情\" src=\"data:\(mime);base64,\(data.base64EncodedString())\">"
    }

    private func renderLink(_ payload: [String: Any]) -> String {
        let title = Self.escape((payload["title"] as? String) ?? "链接")
        let des = Self.escape((payload["des"] as? String) ?? "")
        let url = (payload["url"] as? String) ?? ""
        var html = "<div class=\"link-card\"><div class=\"link-title\">\(title)</div>"
        if !des.isEmpty { html += "<div class=\"link-desc\">\(des)</div>" }
        if let safe = Self.safeURL(url) {
            html += "<div><a href=\"\(Self.escape(safe))\" rel=\"noopener noreferrer\">\(Self.escape(safe))</a></div>"
        } else if !url.isEmpty {
            html += "<div class=\"muted\">\(Self.escape(url))</div>"
        }
        html += "</div>"
        return html
    }

    private func renderCard(_ payload: [String: Any]) -> String {
        let title = (payload["title"] as? String) ?? ""
        let des = (payload["des"] as? String) ?? ""
        let nickname = (payload["nickname"] as? String) ?? ""
        let label = (payload["label"] as? String) ?? ""
        let poiname = (payload["poiname"] as? String) ?? ""
        let parts = [title, des, nickname, label, poiname].filter { !$0.isEmpty }.map(Self.escape)
        let text = parts.isEmpty ? "[卡片消息]" : parts.joined(separator: "<br>")
        return "<div class=\"card\">\(text)</div>"
    }

    // MARK: - Copy files

    private func copyToExport(url: URL, sha: String?, originalName: String, folder: String, state: inout ExportState) throws -> String {
        let key = folder + ":" + (sha ?? url.path)
        if let existing = state.copiedFiles[key] { return existing }
        let dir = state.outputDirectory.appendingPathComponent(folder, isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        var name = Self.sanitizeFileName(originalName)
        if name.isEmpty { name = "file" }
        if state.fileNamesUsed.contains(name.lowercased()) {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            let suffix = String((sha ?? UUID().uuidString).prefix(8))
            name = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
        }
        var counter = 1
        var candidate = name
        while state.fileNamesUsed.contains(candidate.lowercased()) {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            candidate = ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)"
            counter += 1
        }
        let destination = dir.appendingPathComponent(candidate)
        try fileManager.copyItem(at: url, to: destination)
        state.fileNamesUsed.insert(candidate.lowercased())
        let rel = "\(folder)/\(candidate)"
        state.copiedFiles[key] = rel
        return rel
    }

    // MARK: - Pagination

    private static let pageOverheadBytes = 1800

    private static func paginate(
        rendered: [(message: StoredMessage, html: String)],
        limit: Int,
        baseOverhead: Int
    ) -> [[(message: StoredMessage, html: String)]] {
        guard !rendered.isEmpty else { return [[]] }
        var pages: [[(message: StoredMessage, html: String)]] = []
        var current: [(message: StoredMessage, html: String)] = []
        var currentSize = baseOverhead
        for item in rendered {
            let itemSize = Data(item.html.utf8).count + 16
            if !current.isEmpty && currentSize + itemSize > limit {
                pages.append(current)
                current = []
                currentSize = baseOverhead
            }
            current.append(item)
            currentSize += itemSize
        }
        if !current.isEmpty { pages.append(current) }
        return pages
    }

    // MARK: - Templates

    private static func pageHTML(
        conversation: Conversation,
        messages: [StoredMessage],
        renderedMessages: [String],
        pageIndex: Int,
        totalPages: Int,
        prevHref: String?,
        nextHref: String?,
        rootPrefix: String
    ) -> String {
        let firstTime = messages.first.map { formatTime($0.createTime) } ?? ""
        let lastTime = messages.last.map { formatTime($0.createTime) } ?? ""
        var nav = "<a href=\"\(rootPrefix)index.html\">← 返回索引</a>"
        if let prevHref { nav += " <a href=\"\(prevHref)\">上一页</a>" }
        nav += " <span>第 \(pageIndex) / \(totalPages) 页</span>"
        if let nextHref { nav += " <a href=\"\(nextHref)\">下一页</a>" }
        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(conversation.displayName)) - 第 \(pageIndex) 页</title>
        <link rel="stylesheet" href="\(rootPrefix)assets/style.css">
        </head>
        <body class="chat-page">
        <header class="chat-header">
          <h1>\(escape(conversation.displayName))</h1>
          <div class="sub">\(escape(formatTime(conversation.sortTimestamp))) · 本页 \(messages.count) 条 · \(escape(firstTime)) ~ \(escape(lastTime))</div>
          <nav>\(nav)</nav>
        </header>
        <main class="messages">
        \(renderedMessages.joined(separator: "\n"))
        </main>
        <footer class="chat-footer"><nav>\(nav)</nav></footer>
        <script src="\(rootPrefix)assets/app.js"></script>
        </body>
        </html>
        """
    }

    private static func indexSectionHTML(conversation: Conversation, pages: [ExportedPage], rootPrefix: String) -> String {
        var items = ""
        for page in pages {
            let range = page.firstTimestamp > 0 ? " · \(formatTime(page.firstTimestamp)) ~ \(formatTime(page.lastTimestamp))" : ""
            items += "<li><a href=\"\(rootPrefix)\(page.relativePath)\">第 \(page.pageIndex) 页</a><span class=\"muted\"> · \(page.messageCount) 条\(range) · \(formatBytes(Int64(page.byteSize)))</span></li>\n"
        }
        return """
        <section class="index-section">
          <h2>\(escape(conversation.displayName))</h2>
          <div class="sub">\(escape(conversation.username)) · 共 \(pages.reduce(0) { $0 + $1.messageCount }) 条消息 · \(pages.count) 个页面</div>
          <ol>
        \(items)
          </ol>
        </section>
        """
    }

    private static func indexHTML(title: String, sections: [String], totalMessages: Int, totalPages: Int) -> String {
        """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <link rel="stylesheet" href="assets/style.css">
        </head>
        <body class="index-page">
        <header>
          <h1>\(escape(title))</h1>
          <div class="sub">共 \(totalMessages) 条消息 · \(totalPages) 个页面 · 导出时间 \(escape(formatTime(Int64(Date().timeIntervalSince1970))))</div>
        </header>
        <main>
        \(sections.joined(separator: "\n"))
        </main>
        </body>
        </html>
        """
    }

    private static func manifestJSON(pages: [ExportedPage], totalMessages: Int) -> String {
        let obj: [String: Any] = [
            "version": 1,
            "total_messages": totalMessages,
            "pages": pages.map { p in
                [
                    "conversation_id": p.conversationID,
                    "conversation": p.conversationName,
                    "path": p.relativePath,
                    "page_index": p.pageIndex,
                    "message_count": p.messageCount,
                    "first_timestamp": p.firstTimestamp,
                    "last_timestamp": p.lastTimestamp,
                    "bytes": p.byteSize,
                ] as [String: Any]
            },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    // MARK: - Helpers

    static func escape(_ string: String) -> String {
        string.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func sniffImageMime(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(16))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if b.count >= 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 { return "image/gif" }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return "image/webp" }
        return nil
    }

    static func safeURL(_ string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else { return nil }
        if ["http", "https", "mailto"].contains(scheme) { return trimmed }
        return nil
    }

    static func sanitizeFileName(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0\n\r\t")
        var cleaned = name.components(separatedBy: invalid).joined(separator: "_")
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 120 {
            let ext = (cleaned as NSString).pathExtension
            let stem = (cleaned as NSString).deletingPathExtension
            cleaned = String(stem.prefix(100)) + (ext.isEmpty ? "" : ".\(ext)")
        }
        return cleaned
    }

    static func slug(for conversation: Conversation) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0\n\r\t ")
        let cleaned = conversation.username.components(separatedBy: invalid).joined(separator: "_")
        let safe = cleaned.isEmpty ? "conv" : cleaned
        return "\(conversation.id)-\(safe.prefix(60))"
    }

    static func formatTime(_ ts: Int64) -> String {
        guard ts > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(ts))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024)
    }

    static func decodeJSON(_ string: String) -> [String: Any] {
        guard let data = string.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private func displayName(for username: String, conversation: Conversation) -> String {
        if username == conversation.username { return conversation.displayName }
        if let row = try? store.db.queryOne(
            "SELECT display_name, remark, nick_name FROM contact WHERE username = ?",
            [.text(username)]
        ) {
            if let d = row.string(0), !d.isEmpty, d != username { return d }
            if let r = row.string(1), !r.isEmpty { return r }
            if let n = row.string(2), !n.isEmpty { return n }
        }
        return username
    }

    private static let stylesheet = """
    :root { color-scheme: light dark; --bg:#f4f4f5; --card:#ffffff; --text:#1f2328; --muted:#6b7280; --border:#e5e7eb; --accent:#07c160; --out:#d9fdd3; }
    @media (prefers-color-scheme: dark) { :root { --bg:#111315; --card:#1c1f22; --text:#e6e6e6; --muted:#9ca3af; --border:#2a2f35; --out:#1f5c3a; } }
    * { box-sizing: border-box; }
    body { margin:0; background:var(--bg); color:var(--text); font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", Arial, sans-serif; line-height:1.55; }
    header, main, footer { max-width: 920px; margin: 0 auto; padding: 16px; }
    h1 { font-size: 22px; margin: 0 0 6px; }
    h2 { font-size: 18px; margin: 0 0 4px; }
    .sub, .muted { color: var(--muted); font-size: 13px; }
    nav { margin-top: 8px; font-size: 14px; }
    nav a { margin-right: 10px; color: var(--accent); text-decoration: none; }
    .index-section { background: var(--card); border:1px solid var(--border); border-radius:10px; padding:16px; margin-bottom:16px; }
    .index-section ol { padding-left: 22px; }
    .index-section li { margin: 6px 0; }
    .index-section a { color: var(--accent); text-decoration: none; }
    .messages { display:flex; flex-direction:column; gap:12px; }
    .msg { display:flex; flex-direction:row; align-items:flex-start; gap:8px; max-width: 84%; align-self: flex-start; }
    .msg.outgoing { align-self: flex-end; flex-direction: row-reverse; }
    .msg.system { align-self: center; max-width: 92%; }
    .msg-content { display:flex; flex-direction:column; align-items:flex-start; min-width:0; }
    .msg.outgoing .msg-content { align-items:flex-end; }
    .msg.system .msg-content { align-items:center; }
    .avatar { width:32px; height:32px; border-radius:50%; object-fit:cover; flex:none; }
    .avatar-fallback { display:flex; align-items:center; justify-content:center; color:#fff; font-weight:600; font-size:14px; }
    .meta { font-size: 12px; color: var(--muted); margin-bottom: 3px; display:flex; gap:8px; }
    .bubble { background: var(--card); border:1px solid var(--border); border-radius: 10px; padding: 9px 12px; word-break: break-word; overflow-wrap: anywhere; }
    .msg.outgoing .bubble { background: var(--out); }
    .msg.system .bubble { background: transparent; border: none; color: var(--muted); font-size: 13px; }
    .msg-image, .msg-sticker { max-width: 100%; height: auto; border-radius: 8px; display:block; cursor: zoom-in; }
    .lightbox { position:fixed; inset:0; background:rgba(0,0,0,0.86); display:none; align-items:center; justify-content:center; z-index:999; padding:24px; cursor:zoom-out; }
    .lightbox.open { display:flex; }
    .lightbox img { max-width:100%; max-height:100%; border-radius:6px; box-shadow:0 8px 40px rgba(0,0,0,0.5); cursor:default; }
    .msg-sticker { max-width: 180px; }
    video { max-width: 100%; border-radius: 8px; }
    audio { width: 260px; max-width: 100%; }
    .file-card, .link-card, .card { border:1px solid var(--border); border-radius: 8px; padding: 8px 10px; background: var(--card); }
    .link-title { font-weight: 600; }
    .link-desc { color: var(--muted); font-size: 13px; margin: 3px 0; }
    .transcript { margin-bottom: 6px; }
    .missing { color: var(--muted); font-style: italic; }
    .raw { white-space: pre-wrap; font-size: 12px; }
    a { color: var(--accent); }
    """

    private static let script = """
    (function () {
      function getLightbox() {
        var box = document.getElementById('fig-lightbox');
        if (!box) {
          box = document.createElement('div');
          box.id = 'fig-lightbox';
          box.className = 'lightbox';
          var img = document.createElement('img');
          img.alt = '';
          img.addEventListener('click', function (e) { e.stopPropagation(); });
          box.appendChild(img);
          box.addEventListener('click', function () { box.classList.remove('open'); });
          document.body.appendChild(box);
        }
        return box;
      }
      document.addEventListener('click', function (e) {
        var target = e.target;
        if (!target || !target.closest) return;
        var img = target.closest('.msg-image, .msg-sticker');
        if (!img || !img.getAttribute('src')) return;
        var box = getLightbox();
        box.querySelector('img').src = img.getAttribute('src');
        box.classList.add('open');
      });
      document.addEventListener('keydown', function (e) {
        if (e.key === 'Escape') {
          var box = document.getElementById('fig-lightbox');
          if (box) box.classList.remove('open');
        }
      });
    })();
    """
}
