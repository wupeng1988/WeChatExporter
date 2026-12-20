import AppKit
import FigCore
import FigExport
import SwiftUI

struct ExportSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var format: ExportFormat = .html
    @State private var messagesPerPage: Int = 100
    @State private var includeMedia = true
    @State private var outputPath: String = ""

    private var selectedConversations: [Conversation] {
        if model.selectedConversationIDs.isEmpty {
            if let c = model.selectedConversation { return [c] }
            return []
        }
        return model.conversations.filter { model.selectedConversationIDs.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("导出聊天记录").font(.title2).fontWeight(.semibold)
            Text("将导出 \(selectedConversations.count) 个会话：\(selectedConversations.map(\.displayName).prefix(4).joined(separator: "、"))\(selectedConversations.count > 4 ? " 等" : "")")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("导出格式", selection: $format) {
                ForEach(ExportFormat.allCases, id: \.self) { f in
                    Text(f.displayName).tag(f)
                }
            }
            if format == .html {
                HStack {
                    Text("每页消息条数")
                    TextField("100", value: $messagesPerPage, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                    Text("条（按消息条数分页，单条消息不拆分）").foregroundStyle(.secondary)
                }
                .font(.callout)
                Toggle("包含媒体与文件（图片内嵌、文件复制后超链接下载）", isOn: $includeMedia)
            } else {
                Text(format == .txt ? "每个会话导出为 chat.txt。" : "每个会话导出为 chat.json。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("输出目录").font(.callout)
                HStack {
                    TextField("选择输出目录", text: $outputPath)
                        .textFieldStyle(.roundedBorder)
                    Button("选择…") { chooseDirectory() }
                }
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button {
                    let url = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath, isDirectory: true)
                    model.exportSelected(format: format, messagesPerPage: messagesPerPage, outputDirectory: url, includeMedia: includeMedia)
                    dismiss()
                } label: {
                    Label("开始导出", systemImage: "square.and.arrow.up")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.borderedProminent)
                .disabled(selectedConversations.isEmpty || outputPath.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            messagesPerPage = model.exportMessagesPerPage
            if outputPath.isEmpty {
                let f = DateFormatter()
                f.dateFormat = "yyyyMMdd-HHmmss"
                outputPath = NSHomeDirectory() + "/Downloads/fig-export-" + f.string(from: Date())
            }
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择输出目录"
        if panel.runModal() == .OK, let url = panel.url {
            outputPath = url.path
        }
    }
}
