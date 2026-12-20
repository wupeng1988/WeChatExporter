import SwiftUI
import FigUI

@main
struct FigApp: App {
    var body: some Scene {
        WindowGroup("fig — 微信聊天记录归档") {
            FigRootView()
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
