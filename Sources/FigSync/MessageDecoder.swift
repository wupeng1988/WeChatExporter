import Foundation
import FigCore
import FigWeChatSource


public struct MessageDecoder {
    public let selfUsername: String

    public init(selfUsername: String) {
        self.selfUsername = selfUsername
    }

    public func decode(_ row: SourceMessageRow) -> DecodedMessage {
        let rawU = UInt64(bitPattern: row.rawType)
        let base = Int64(rawU & 0xFFFF_FFFF)
        let subtype = Int64(rawU >> 32)
        let content = row.contentText ?? ""
        let sender = row.senderUsername
        let direction: String
        if sender.isEmpty {
            direction = "system"
        } else if sender == selfUsername {
            direction = "outgoing"
        } else {
            direction = "incoming"
        }

        var message = DecodedMessage(
            category: MessageCategory.unknown,
            typeBase: base,
            subtype: subtype,
            senderUsername: sender,
            direction: direction,
            payloadJSON: "{}",
            searchText: "",
            status: "ok"
        )

        switch base {
        case 1:
            message.category = MessageCategory.text
            message.payloadJSON = Self.json(["v": 1, "text": content])
            message.searchText = content
        case 3:
            message = decodeImage(content: content, base: base, subtype: subtype, sender: sender, direction: direction)
        case 34:
            message = decodeVoice(content: content, base: base, subtype: subtype, sender: sender, direction: direction)
        case 43:
            message = decodeVideo(content: content, base: base, subtype: subtype, sender: sender, direction: direction)
        case 47:
            message = decodeSticker(content: content, base: base, subtype: subtype, sender: sender, direction: direction)
        case 48:
            message = decodeLocation(content: content, base: base, subtype: subtype, sender: sender, direction: direction)
        case 49:
            message = decodeAppMessage(content: content, base: base, subtype: subtype, sender: sender, direction: direction)
        case 42:
            message = decodeContactCard(content: content, base: base, subtype: subtype, sender: sender, direction: direction)
        case 50:
            let node = XMLTree.parse(content)
            let attrs = node?.attributes ?? [:]
            message.category = MessageCategory.call
            message.payloadJSON = Self.json(["v": 1, "raw_attrs": attrs, "raw": String(content.prefix(4000))])
            message.searchText = "通话"
        case 51:
            message.category = MessageCategory.system
            message.payloadJSON = Self.json(["v": 1, "text": content])
            message.searchText = Self.plainTextFromXML(content)
        case 10000:
            let text = Self.plainTextFromXML(content)
            message.category = MessageCategory.system
            message.payloadJSON = Self.json(["v": 1, "text": text])
            message.searchText = text
        case 10002:
            let node = XMLTree.parse(content)
            let replace = node?.firstDescendant("replacemsg")?.text ?? ""
            let text = replace.trimmingCharacters(in: .whitespacesAndNewlines)
            message.category = MessageCategory.revoke
            message.payloadJSON = Self.json(["v": 1, "text": text, "sysmsg_type": node?.attributes["type"] ?? ""])
            message.searchText = text
        default:
            message.category = MessageCategory.unknown
            message.status = "unknown_type"
            let prefix = content.hasPrefix("<") ? "" : String(content.prefix(2000))
            message.payloadJSON = Self.json(["v": 1, "raw_type": row.rawType, "raw_preview": prefix])
            message.searchText = prefix
        }
        return message
    }

    // MARK: - Type decoders

    private func decodeImage(content: String, base: Int64, subtype: Int64, sender: String, direction: String) -> DecodedMessage {
        let node = XMLTree.parse(content)
        let img = node?.firstDescendant("img") ?? node
        let attrs = img?.attributes ?? [:]
        let md5 = attrs["md5"] ?? attrs["originsourcemd5"] ?? ""
        let width = Int(attrs["cdnthumbwidth"] ?? attrs["width"] ?? "")
        let height = Int(attrs["cdnthumbheight"] ?? attrs["height"] ?? "")
        let fullLength = Int64(attrs["length"] ?? "") ?? 0
        let payload = Self.json([
            "v": 1, "md5": md5, "width": width ?? 0, "height": height ?? 0,
            "aeskey": attrs["aeskey"] ?? "", "cdnthumburl": attrs["cdnthumburl"] ?? "",
            "attrs": attrs,
        ])
        var attachment = Attachment(
            role: "main", kind: "image", size: fullLength, originalName: "",
            width: width, height: height, status: "pending",
            extraJSON: Self.json(["md5": md5, "aeskey": attrs["aeskey"] ?? "", "attrs": attrs])
        )
        if !md5.isEmpty { attachment.sourceRelPath = "image:\(md5)" }
        return DecodedMessage(
            category: MessageCategory.image, typeBase: base, subtype: subtype,
            senderUsername: sender, direction: direction, payloadJSON: payload,
            searchText: "", status: "ok", parserVersion: ParserVersion.current,
            attachments: [attachment]
        )
    }

    private func decodeVoice(content: String, base: Int64, subtype: Int64, sender: String, direction: String) -> DecodedMessage {
        let node = XMLTree.parse(content)
        let voice = node?.firstDescendant("voicemsg") ?? node
        let attrs = voice?.attributes ?? [:]
        let duration = Int(attrs["voicelength"] ?? attrs["length"] ?? "")
        let payload = Self.json(["v": 1, "duration_ms": duration ?? 0, "attrs": attrs])
        let attachment = Attachment(
            role: "main", kind: "voice", durationMs: duration, status: "pending",
            extraJSON: Self.json(["attrs": attrs])
        )
        return DecodedMessage(
            category: MessageCategory.voice, typeBase: base, subtype: subtype,
            senderUsername: sender, direction: direction, payloadJSON: payload,
            searchText: "", status: "ok", parserVersion: ParserVersion.current,
            attachments: [attachment]
        )
    }

    private func decodeVideo(content: String, base: Int64, subtype: Int64, sender: String, direction: String) -> DecodedMessage {
        let node = XMLTree.parse(content)
        let video = node?.firstDescendant("videomsg") ?? node
        let attrs = video?.attributes ?? [:]
        let md5 = attrs["md5"] ?? ""
        let duration = Int(attrs["playlength"] ?? attrs["length"] ?? "")
        let fullLength = Int64(attrs["length"] ?? "") ?? 0
        let payload = Self.json([
            "v": 1, "md5": md5, "duration_ms": duration ?? 0, "attrs": attrs,
        ])
        var attachment = Attachment(
            role: "main", kind: "video", size: fullLength, durationMs: duration, status: "pending",
            extraJSON: Self.json(["md5": md5, "attrs": attrs])
        )
        if !md5.isEmpty { attachment.sourceRelPath = "video:\(md5)" }
        return DecodedMessage(
            category: MessageCategory.video, typeBase: base, subtype: subtype,
            senderUsername: sender, direction: direction, payloadJSON: payload,
            searchText: "", status: "ok", parserVersion: ParserVersion.current,
            attachments: [attachment]
        )
    }

    private func decodeSticker(content: String, base: Int64, subtype: Int64, sender: String, direction: String) -> DecodedMessage {
        let node = XMLTree.parse(content)
        let emoji = node?.firstDescendant("emoji") ?? node
        let attrs = emoji?.attributes ?? [:]
        let md5 = attrs["md5"] ?? ""
        let payload = Self.json(["v": 1, "md5": md5, "attrs": attrs])
        var attachment = Attachment(
            role: "main", kind: "sticker", status: "pending",
            extraJSON: Self.json(["md5": md5, "attrs": attrs])
        )
        if !md5.isEmpty { attachment.sourceRelPath = "sticker:\(md5)" }
        return DecodedMessage(
            category: MessageCategory.sticker, typeBase: base, subtype: subtype,
            senderUsername: sender, direction: direction, payloadJSON: payload,
            searchText: "", status: "ok", parserVersion: ParserVersion.current,
            attachments: [attachment]
        )
    }

    private func decodeLocation(content: String, base: Int64, subtype: Int64, sender: String, direction: String) -> DecodedMessage {
        let node = XMLTree.parse(content)
        let location = node?.firstDescendant("location") ?? node
        let attrs = location?.attributes ?? [:]
        let label = attrs["label"] ?? ""
        let poi = attrs["poiname"] ?? ""
        let payload = Self.json(["v": 1, "x": attrs["x"] ?? "", "y": attrs["y"] ?? "", "label": label, "poiname": poi, "attrs": attrs])
        return DecodedMessage(
            category: MessageCategory.card, typeBase: base, subtype: subtype,
            senderUsername: sender, direction: direction, payloadJSON: payload,
            searchText: [label, poi].filter { !$0.isEmpty }.joined(separator: " "),
            status: "ok", parserVersion: ParserVersion.current
        )
    }

    private func decodeAppMessage(content: String, base: Int64, subtype: Int64, sender: String, direction: String) -> DecodedMessage {
        let root = XMLTree.parse(content)
        let appmsg = root?.firstDescendant("appmsg")
        let title = appmsg?.child("title")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let des = appmsg?.child("des")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let url = appmsg?.child("url")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appType = appmsg?.child("type")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let md5 = appmsg?.child("md5")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appattach = appmsg?.child("appattach")
        let totalLen = Int(appattach?.child("totallen")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        let fileExt = appattach?.child("fileext")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let attachID = appattach?.child("attachid")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sourceName = appmsg?.child("sourcedisplayname")?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let category: String
        var attachments: [Attachment] = []
        if subtype == 6 || (!attachID.isEmpty && !fileExt.isEmpty) || (subtype == 0 && appType == "6") {
            category = MessageCategory.file
            let name = title.isEmpty ? "未命名文件.\(fileExt)" : title
            var attachment = Attachment(
                role: "main", kind: "file", size: Int64(totalLen), mime: MediaResolver.mimeType(for: fileExt, defaultKind: "file"),
                originalName: name, status: "pending",
                extraJSON: Self.json(["md5": md5, "fileext": fileExt, "attachid": attachID, "totallen": totalLen, "aeskey": appattach?.child("aeskey")?.text ?? ""])
            )
            attachment.sourceRelPath = "file:\(md5):\(name)"
            attachments.append(attachment)
        } else if subtype == 62 || appType == "62" {
            category = MessageCategory.system
        } else if subtype == 53 || appType == "53" || appType == "57" {
            category = MessageCategory.card
        } else if !url.isEmpty || subtype == 4 || subtype == 5 || appType == "5" {
            category = MessageCategory.link
        } else {
            category = MessageCategory.card
        }

        let searchParts: [String]
        if category == MessageCategory.file {
            searchParts = [title]
        } else if category == MessageCategory.system {
            searchParts = [title]
        } else {
            searchParts = [title, des, sourceName]
        }
        let payload = Self.json([
            "v": 1, "app_type": appType, "title": title, "des": des, "url": url,
            "md5": md5, "fileext": fileExt, "totallen": totalLen, "attachid": attachID,
            "sourcedisplayname": sourceName,
            "has_thumb": appattach?.child("cdnthumburl")?.text.isEmpty == false,
        ])
        return DecodedMessage(
            category: category, typeBase: base, subtype: subtype,
            senderUsername: sender, direction: direction, payloadJSON: payload,
            searchText: searchParts.filter { !$0.isEmpty }.joined(separator: " "),
            status: "ok", parserVersion: ParserVersion.current, attachments: attachments
        )
    }

    private func decodeContactCard(content: String, base: Int64, subtype: Int64, sender: String, direction: String) -> DecodedMessage {
        let root = XMLTree.parse(content)
        let attrs = root?.attributes ?? [:]
        let nickname = attrs["nickname"] ?? ""
        let username = attrs["username"] ?? ""
        let payload = Self.json(["v": 1, "username": username, "nickname": nickname, "attrs": attrs])
        return DecodedMessage(
            category: MessageCategory.card, typeBase: base, subtype: subtype,
            senderUsername: sender, direction: direction, payloadJSON: payload,
            searchText: [nickname, username].filter { !$0.isEmpty }.joined(separator: " "),
            status: "ok", parserVersion: ParserVersion.current
        )
    }

    // MARK: - Helpers

    static func plainTextFromXML(_ content: String) -> String {
        if content.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") {
            if let root = XMLTree.parse(content) {
                let replace = root.firstDescendant("replacemsg")?.text ?? ""
                if !replace.isEmpty { return replace.trimmingCharacters(in: .whitespacesAndNewlines) }
                let text = root.allText()
                if !text.isEmpty { return text }
            }
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func json(_ object: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }
}
