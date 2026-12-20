import AppKit
import AVFoundation
import AVKit
import FigCore
import SwiftUI

struct AvatarView: View {
    @EnvironmentObject private var model: AppModel
    let username: String
    let name: String
    let size: CGFloat
    var avatarSha256: String? = nil

    var body: some View {
        Group {
            if let sha = avatarSha256, let image = model.avatarImage(sha: sha) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Circle().fill(Color(nsColor: FigFormat.avatarColor(for: username)))
                    Text(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).isEmpty ? "?" : String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)))
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

struct MessageBubbleView: View {
    @EnvironmentObject private var model: AppModel
    let message: StoredMessage
    let conversation: Conversation
    @StateObject private var audioPlayer = AudioPlayerModel()
    @State private var imageCache: NSImage?
    @State private var showRaw = false

    private var payload: [String: Any] { FigFormat.payload(message.payloadJSON) }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if message.direction == "outgoing" { Spacer(minLength: 40) }
            if message.direction != "outgoing" && message.direction != "system" {
                AvatarView(
                    username: message.senderUsername,
                    name: senderName,
                    size: 30,
                    avatarSha256: model.avatarSha(for: message.senderUsername, conversation: conversation)
                )
            }
            VStack(alignment: message.direction == "outgoing" ? .trailing : .leading, spacing: 3) {
                if message.direction != "system" {
                    HStack(spacing: 6) {
                        if message.direction != "outgoing" {
                            Text(senderName).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(FigFormat.time(message.createTime)).font(.caption2).foregroundStyle(.tertiary)
                    }
                } else {
                    Text(FigFormat.time(message.createTime)).font(.caption2).foregroundStyle(.tertiary)
                }
                content
            }
            if message.direction == "outgoing" {
                AvatarView(
                    username: message.senderUsername,
                    name: "我",
                    size: 30,
                    avatarSha256: model.avatarSha(for: message.senderUsername, conversation: conversation)
                )
            }
            if message.direction != "outgoing" { Spacer(minLength: 40) }
        }
        .frame(maxWidth: .infinity, alignment: message.direction == "outgoing" ? .trailing : (message.direction == "system" ? .center : .leading))
        .id(message.id)
    }

    private var senderName: String {
        if message.direction == "outgoing" { return "我" }
        if message.senderUsername.isEmpty { return "系统" }
        return model.senderDisplayName(for: message.senderUsername, conversation: conversation)
    }

    private var bubbleBackground: Color {
        switch message.direction {
        case "outgoing": return Color.accentColor.opacity(0.18)
        case "system": return Color.clear
        default: return Color(nsColor: .controlBackgroundColor)
        }
    }

    @ViewBuilder private var content: some View {
        Group {
            switch message.category {
            case MessageCategory.text:
                Text((payload["text"] as? String) ?? message.searchText)
                    .textSelection(.enabled)
            case MessageCategory.image:
                imageView
            case MessageCategory.voice:
                voiceView
            case MessageCategory.video:
                videoView
            case MessageCategory.file:
                fileView
            case MessageCategory.sticker:
                stickerView
            case MessageCategory.link:
                linkView
            case MessageCategory.card:
                cardView
            case MessageCategory.call:
                Text("📞 通话").foregroundStyle(.secondary)
            case MessageCategory.revoke:
                Text((payload["text"] as? String) ?? "撤回了一条消息").foregroundStyle(.secondary)
            case MessageCategory.system:
                Text((payload["text"] as? String) ?? message.searchText).foregroundStyle(.secondary).font(.callout)
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Text("[未知消息类型 \(message.typeRaw)]").foregroundStyle(.secondary)
                    if let preview = payload["raw_preview"] as? String, !preview.isEmpty {
                        Text(preview).font(.caption2).foregroundStyle(.tertiary).lineLimit(3)
                    }
                }
            }
        }
        .padding(message.direction == "system" ? 2 : 8)
        .background(bubbleBackground)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Media views

    private func mediaURL(_ attachment: FigCore.Attachment) -> URL? {
        guard let rel = attachment.storedRelPath else { return nil }
        return model.store?.media.url(for: rel)
    }

    @ViewBuilder private var imageView: some View {
        if let att = message.attachments.first(where: { $0.kind == "image" }), (att.status == "present" || att.status == "thumb"), let url = mediaURL(att) {
            if let image = imageCache ?? NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 280, maxHeight: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .onTapGesture { model.openFile(url) }
                    .onAppear { if imageCache == nil { imageCache = image } }
            } else {
                Text("[图片无法读取]").foregroundStyle(.secondary)
            }
        } else {
            Text("[图片不可用]").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var stickerView: some View {
        if let att = message.attachments.first(where: { $0.kind == "sticker" }), (att.status == "present" || att.status == "thumb"), let url = mediaURL(att), let image = NSImage(contentsOf: url) {
            Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 140, maxHeight: 140)
        } else {
            Text("[动画表情不可用]").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var voiceView: some View {
        if let att = message.attachments.first(where: { $0.kind == "voice" }), att.status == "present", let url = mediaURL(att) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Button {
                        audioPlayer.toggle(attachmentID: att.id ?? message.id, url: url)
                    } label: {
                        Image(systemName: audioPlayer.playingAttachmentID == (att.id ?? message.id) ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title2)
                    }
                    .buttonStyle(.plain)
                    if let ms = att.durationMs, ms > 0 {
                        Text("\(max(1, ms / 1000))″").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("语音").font(.caption).foregroundStyle(.secondary)
                }
                if !att.transcription.isEmpty {
                    Text(att.transcription).textSelection(.enabled).font(.callout)
                } else {
                    Text("（未转写）").font(.caption2).foregroundStyle(.tertiary)
                }
            }
        } else {
            Text("[语音不可用]").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var videoView: some View {
        if let att = message.attachments.first(where: { $0.kind == "video" }), att.status == "present", let url = mediaURL(att) {
            VStack(alignment: .leading, spacing: 4) {
                VideoPlayer(player: AVPlayer(url: url))
                    .frame(width: 300, height: 180)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Button("用默认播放器打开") { model.openFile(url) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        } else {
            Text("[视频不可用]").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var fileView: some View {
        let title = (payload["title"] as? String) ?? message.attachments.first?.originalName ?? "文件"
        if let att = message.attachments.first(where: { $0.kind == "file" }), att.status == "present", let url = mediaURL(att) {
            HStack(spacing: 8) {
                Image(systemName: "doc.fill").font(.title2).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(att.originalName.isEmpty ? title : att.originalName).lineLimit(2)
                    Text(FigFormat.bytes(att.size)).font(.caption).foregroundStyle(.secondary)
                }
                Button("打开") { model.openFile(url) }
                Button("在 Finder 中显示") { model.openURLInFinder(url) }
                    .buttonStyle(.link)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "doc").foregroundStyle(.secondary)
                Text("\(title)（文件不可用）").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var linkView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text((payload["title"] as? String) ?? "链接").font(.headline)
            let des = (payload["des"] as? String) ?? ""
            if !des.isEmpty { Text(des).font(.callout).foregroundStyle(.secondary) }
            if let urlString = payload["url"] as? String, let url = URL(string: urlString),
               let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                Link(urlString, destination: url).font(.caption).lineLimit(2)
            }
        }
    }

    @ViewBuilder private var cardView: some View {
        VStack(alignment: .leading, spacing: 4) {
            let parts = [
                payload["title"] as? String, payload["des"] as? String,
                payload["nickname"] as? String, payload["label"] as? String,
                payload["poiname"] as? String,
            ].compactMap { $0 }.filter { !$0.isEmpty }
            if parts.isEmpty {
                Text("[卡片消息]").foregroundStyle(.secondary)
            } else {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    Text(part).textSelection(.enabled)
                }
            }
        }
    }
}
