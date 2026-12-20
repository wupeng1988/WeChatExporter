import Foundation

/// System Integrity Protection status on macOS.
/// WeChat 4.x key extraction via LLDB / task_for_pid requires SIP disabled;
/// when SIP is enabled we default to the temporary-copy capture path.
public enum SIPStatus {
    public static func isEnabled() -> Bool {
        guard let output = csrutilStatus() else { return true }
        let lower = output.lowercased()
        if lower.contains("system integrity protection status: disabled") { return false }
        if lower.contains("system integrity protection status: enabled") { return true }
        // Some macOS versions/localizations: treat explicit "disabled" as off,
        // otherwise assume enabled so the no-SIP-required path is preferred.
        if lower.contains("disabled") && !lower.contains("enabled") { return false }
        return true
    }

    static var label: String { isEnabled() ? "已开启" : "已关闭" }

    private static func csrutilStatus() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/csrutil")
        process.arguments = ["status"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
