import Foundation

public enum FigError: LocalizedError, Equatable {
    case io(String)
    case database(String)
    case migration(String)
    case config(String)
    case sourceUnavailable(String)
    case storageUnavailable(String)
    case crypto(String)
    case export(String)
    case cloud(String)
    case cancelled
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .io(let message): return "I/O 错误：\(message)"
        case .database(let message): return "数据库错误：\(message)"
        case .migration(let message): return "数据库迁移失败：\(message)"
        case .config(let message): return "配置错误：\(message)"
        case .sourceUnavailable(let message): return "微信数据不可用：\(message)"
        case .storageUnavailable(let message): return "数据存储不可用：\(message)"
        case .crypto(let message): return "加密错误：\(message)"
        case .export(let message): return "导出失败：\(message)"
        case .cloud(let message): return "云盘错误：\(message)"
        case .cancelled: return "操作已取消"
        case .notFound(let message): return "未找到：\(message)"
        }
    }
}
