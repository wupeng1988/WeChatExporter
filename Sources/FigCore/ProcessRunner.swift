import Foundation

public struct ProcessResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    public var succeeded: Bool { status == 0 }

    public init(status: Int32, stdout: String, stderr: String) {
        self.status = status
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum ProcessRunner {
    public static func run(executable: URL, arguments: [String], timeout: TimeInterval? = 120) throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = augmentedEnvironment()
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        if let timeout {
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline {
                usleep(50_000)
            }
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
                let out = outPipe.fileHandleForReading.readDataToEndOfFile()
                let err = errPipe.fileHandleForReading.readDataToEndOfFile()
                return ProcessResult(
                    status: -1,
                    stdout: String(data: out, encoding: .utf8) ?? "",
                    stderr: (String(data: err, encoding: .utf8) ?? "") + "\n进程超时（\(Int(timeout))s）"
                )
            }
        } else {
            process.waitUntilExit()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        let err = errPipe.fileHandleForReading.readDataToEndOfFile()
        return ProcessResult(
            status: process.terminationStatus,
            stdout: String(data: out, encoding: .utf8) ?? "",
            stderr: String(data: err, encoding: .utf8) ?? ""
        )
    }
}


extension ProcessRunner {
    /// Finder 启动的 App PATH 很精简；补充常见用户工具目录，并自动定位 ffmpeg（wx-cli 解码 HEVC 图片时需要）。
    public static func augmentedEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let home = NSHomeDirectory()
        let extraDirs = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/anaconda3/bin",
            "\(home)/miniconda3/bin",
            "\(home)/bin",
        ]
        var parts = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":").map(String.init)
        // 优先使用 App 内置的 ffmpeg，不依赖用户机器上的安装
        let bundledFFmpeg = Bundle.main.resourceURL?.appendingPathComponent("ffmpeg")
        let bundledPath = bundledFFmpeg?.path
        let hasBundled = bundledPath.map { FileManager.default.isExecutableFile(atPath: $0) } ?? false
        if hasBundled, let bundledPath {
            let dir = (bundledPath as NSString).deletingLastPathComponent
            if !parts.contains(dir) { parts.insert(dir, at: 0) }
        }
        for dir in extraDirs where !parts.contains(dir) {
            parts.append(dir)
        }
        env["PATH"] = parts.joined(separator: ":")
        if env["FFMPEG_PATH"]?.isEmpty ?? true {
            if hasBundled, let bundledPath {
                env["FFMPEG_PATH"] = bundledPath
            } else {
                for dir in parts {
                    let candidate = dir + "/ffmpeg"
                    if FileManager.default.isExecutableFile(atPath: candidate) {
                        env["FFMPEG_PATH"] = candidate
                        break
                    }
                }
            }
        }
        return env
    }
}
