import Foundation

public enum ParserVersion {
    /// 2: 支持群聊媒体消息 "wxid:\n<?xml" 前缀、图片 length 优先与缩略图回退
    public static let current = 2
}
