import AppKit
import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedPath = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "tray.and.arrow.down.fill").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading) {
                    Text("欢迎使用 fig").font(.title2).fontWeight(.semibold)
                    Text("把电脑微信里的聊天记录增量归档到 fig，可浏览、搜索、导出，并支持外部硬盘/阿里云盘备份。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Label("数据保存在本机或外置硬盘的自包含目录中", systemImage: "externaldrive")
                Text("默认位置：\(model.storageRootPath.isEmpty ? model.paths.defaultDataRoot.path : model.storageRootPath)")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("选择存储位置…") { chooseStorageRoot() }
                    Button("使用默认本机位置") {
                        model.setStorageRoot(model.paths.defaultDataRoot)
                        selectedPath = model.storageRootPath
                    }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Label("首次同步需要获取微信数据库密钥", systemImage: "key.fill")
                Text("点击主界面左侧的「同步」后：若本机已有密钥会直接解密；否则 fig 会通过临时微信副本等方式引导你完成一次微信登录/扫码。之后同步无需重复登录，除非密钥失效或更换微信账号。")
                    .font(.caption).foregroundStyle(.secondary)
                Label("不会修改或删除微信数据：归档是只读、只追加的", systemImage: "lock.shield")
            }
            Divider()
            HStack {
                Spacer()
                Button("开始使用") {
                    model.completeOnboarding()
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 600)
        .onAppear { selectedPath = model.storageRootPath }
    }

    private func chooseStorageRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择 fig 数据存储位置"
        if panel.runModal() == .OK, let url = panel.url {
            model.setStorageRoot(url)
            selectedPath = url.path
        }
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text("诊断报告").font(.headline)
                Spacer()
                Button("复制报告") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.diagnosticsText, forType: .string)
                }
                Button("关闭") { model.showDiagnostics = false }
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                Text(model.diagnosticsText.isEmpty ? "暂无诊断结果" : model.diagnosticsText)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(20)
        .frame(width: 680, height: 520)
    }
}
