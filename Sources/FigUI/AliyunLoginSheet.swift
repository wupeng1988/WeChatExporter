import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

struct AliyunLoginSheet: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Text("阿里云盘扫码授权").font(.title2).fontWeight(.semibold)
            if let link = Optional(model.aliyunQRCodeLink), !link.isEmpty, let image = Self.qrImage(from: link) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 260, height: 260)
                    .padding(10)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.25)))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08))
                    ProgressView()
                }
                .frame(width: 260, height: 260)
            }
            HStack(spacing: 8) {
                if model.aliyunLoginStatus.contains("扫码") || model.aliyunLoginStatus.contains("等待") || model.aliyunLoginStatus.contains("获取") {
                    ProgressView().controlSize(.small)
                }
                Text(model.aliyunLoginStatus.isEmpty ? "请使用阿里云盘 App 扫描二维码" : model.aliyunLoginStatus)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 22)
            Text("扫码并在手机上确认后，窗口会自动关闭；token 将保存到本机 ~/.aligo/fig.json。")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            HStack(spacing: 12) {
                Button("重新获取二维码") {
                    model.startAliyunLogin()
                }
                .labelStyle(.titleAndIcon)
                Button("取消") {
                    model.cancelAliyunLogin()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 420)
    }

    static func qrImage(from link: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(link.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
