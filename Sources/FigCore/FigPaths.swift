import Foundation

public struct FigPaths: Sendable {
    public let appSupport: URL

    public init(appSupport: URL? = nil) {
        if let appSupport {
            self.appSupport = appSupport
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.appSupport = base.appendingPathComponent("fig", isDirectory: true)
        }
    }

    public var configDB: URL { appSupport.appendingPathComponent("config.db") }
    public var logsDir: URL { appSupport.appendingPathComponent("logs", isDirectory: true) }
    public var defaultDataRoot: URL { appSupport.appendingPathComponent("data", isDirectory: true) }
    public var cacheRoot: URL { appSupport.appendingPathComponent("cache", isDirectory: true) }

    public func ensureAppSupport() throws {
        do {
            try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        } catch {
            throw FigError.io("无法创建应用配置目录 \(appSupport.path): \(error.localizedDescription)")
        }
    }

    public static func accountDirectory(root: URL, accountID: String) -> URL {
        root.appendingPathComponent("accounts", isDirectory: true)
            .appendingPathComponent(accountID, isDirectory: true)
    }

    public static func databaseURL(accountDirectory: URL) -> URL {
        accountDirectory.appendingPathComponent("fig.db")
    }

    public static func mediaDirectory(accountDirectory: URL) -> URL {
        accountDirectory.appendingPathComponent("media", isDirectory: true)
    }

    public static func thumbsDirectory(accountDirectory: URL) -> URL {
        accountDirectory.appendingPathComponent("thumbs", isDirectory: true)
    }
}
