import Foundation

public enum ParserVersion {
    /// 3: 视频消息按 XML length 回退匹配本地 video/*.mp4，并关联同名缩略图
    /// 2: 群聊媒体 XML 前缀、图片 length 优先与缩略图回退
    public static let current = 3
}
