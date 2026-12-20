import Foundation
import FigCore

public enum ExportFormat: String, CaseIterable, Sendable {
    case html
    case txt
    case json

    public var displayName: String {
        switch self {
        case .html: return "HTML（默认，分页 + 索引）"
        case .txt: return "纯文本 TXT"
        case .json: return "JSON"
        }
    }
}

public final class PlainTextExporter {
    private let store: ArchiveStore

    public init(store: ArchiveStore) {
        self.store = store
    }

    public func exportTXT(conversation: Conversation, to outputDirectory: URL) throws -> URL {
        let messages = try store.allMessages(conversationID: conversation.id)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let slug = HTMLExporter.slug(for: conversation)
        let dir = outputDirectory.appendingPathComponent("conv/\(slug)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("chat.txt")
        var text = "微信聊天记录: \(conversation.displayName) (\(conversation.username))\n"
        text += "消息数: \(messages.count)\n"
        text += String(repeating: "=", count: 60) + "\n\n"
        for m in messages {
            let sender = m.direction == "outgoing" ? "我" : (m.senderUsername.isEmpty ? "系统" : m.senderUsername)
            let time = HTMLExporter.formatTime(m.createTime)
            text += "[\(time)] \(sender): \(Self.plainText(m))\n"
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public func exportJSON(conversation: Conversation, to outputDirectory: URL) throws -> URL {
        let messages = try store.allMessages(conversationID: conversation.id)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let slug = HTMLExporter.slug(for: conversation)
        let dir = outputDirectory.appendingPathComponent("conv/\(slug)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("chat.json")
        let items: [[String: Any]] = messages.map { m in
            var item: [String: Any] = [
                "id": m.id,
                "timestamp": m.createTime,
                "time": HTMLExporter.formatTime(m.createTime),
                "sender": m.senderUsername,
                "direction": m.direction,
                "category": m.category,
                "type_raw": m.typeRaw,
                "text": Self.plainText(m),
                "attachments": m.attachments.map { ["kind": $0.kind, "name": $0.originalName, "status": $0.status] as [String: Any] },
            ]
            if let payload = try? JSONSerialization.jsonObject(with: Data(m.payloadJSON.utf8)) {
                item["payload"] = payload
            }
            return item
        }
        let obj: [String: Any] = [
            "conversation": ["username": conversation.username, "display_name": conversation.displayName, "kind": conversation.kind],
            "count": messages.count,
            "messages": items,
        ]
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: url, options: .atomic)
        return url
    }

    public static func plainText(_ m: StoredMessage) -> String {
        let payload = HTMLExporter.decodeJSON(m.payloadJSON)
        switch m.category {
        case MessageCategory.text:
            return (payload["text"] as? String) ?? m.searchText
        case MessageCategory.image:
            return "[图片]"
        case MessageCategory.voice:
            let t = m.attachments.first?.transcription ?? ""
            return t.isEmpty ? "[语音]" : "[语音] \(t)"
        case MessageCategory.video:
            return "[视频]"
        case MessageCategory.file:
            return "[文件] \((payload["title"] as? String) ?? m.attachments.first?.originalName ?? "")"
        case MessageCategory.sticker:
            return "[动画表情]"
        case MessageCategory.link:
            return "[链接] \((payload["title"] as? String) ?? "") \((payload["url"] as? String) ?? "")"
        case MessageCategory.card:
            return "[卡片] \((payload["title"] as? String) ?? (payload["poiname"] as? String) ?? (payload["nickname"] as? String) ?? "")"
        case MessageCategory.call:
            return "[通话]"
        case MessageCategory.revoke:
            return (payload["text"] as? String) ?? "[撤回消息]"
        case MessageCategory.system:
            return (payload["text"] as? String) ?? m.searchText
        default:
            return "[未知消息类型 \(m.typeRaw)]"
        }
    }
}
