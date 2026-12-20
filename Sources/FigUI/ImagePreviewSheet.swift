import AppKit
import SwiftUI

struct ImagePreviewSheet: View {
    @EnvironmentObject private var model: AppModel
    @State private var zoom: CGFloat = 1.0

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(model.previewTitle).font(.headline).lineLimit(1)
                Spacer()
                Button("缩小") { zoom = max(0.25, zoom - 0.25) }
                Button("100%") { zoom = 1.0 }
                Button("放大") { zoom = min(4.0, zoom + 0.25) }
                Button("关闭") { model.showImagePreview = false }
                    .keyboardShortcut(.cancelAction)
            }
            if let image = model.previewImage {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: image.size.width * zoom, height: image.size.height * zoom)
                        .frame(minWidth: 760, minHeight: 560)
                }
                .background(Color.black.opacity(0.9))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(20)
        .frame(width: 860, height: 680)
    }
}
