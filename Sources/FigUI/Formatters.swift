import AppKit
import Foundation

public enum FigFormat {
    public static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    public static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    public static func time(_ ts: Int64) -> String {
        guard ts > 0 else { return "" }
        return timeFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    public static func shortTime(_ ts: Int64) -> String {
        guard ts > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(ts))
        let cal = Calendar.current
        if cal.isDateInToday(date) {
            let f = DateFormatter()
            f.dateFormat = "HH:mm"
            return f.string(from: date)
        }
        if cal.isDateInYesterday(date) { return "昨天" }
        return shortTimeFormatter.string(from: date)
    }

    private static let dayLabelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日 EEEE"
        return f
    }()

    public static func dayLabel(_ ts: Int64) -> String {
        guard ts > 0 else { return "" }
        return dayLabelFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    public static func isSameDay(_ a: Int64, _ b: Int64) -> Bool {
        Calendar.current.isDate(Date(timeIntervalSince1970: TimeInterval(a)), inSameDayAs: Date(timeIntervalSince1970: TimeInterval(b)))
    }

    public static func bytes(_ value: Int64) -> String {
        if value < 1024 { return "\(value) B" }
        let kb = Double(value) / 1024
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        return String(format: "%.2f GB", mb / 1024)
    }

    public static func payload(_ json: String) -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    public static func avatarColor(for username: String) -> NSColor {
        let palette: [NSColor] = [
            .systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemPink, .systemTeal, .systemIndigo, .systemBrown,
        ]
        var hash = 0
        for b in username.utf8 { hash = (hash &* 31 &+ Int(b)) & 0x7FFFFFFF }
        return palette[hash % palette.count]
    }
}
