import AppKit
import Darwin
import Foundation

/// Key capture without disabling SIP:
/// 1. Copy `/Applications/WeChat.app` to a temporary directory (APFS clone).
/// 2. Ad-hoc sign the copy with debug entitlements (official app is untouched).
/// 3. Launch the copy via `open --env` with `CFFIXED_USER_HOME` pointing at the
///    WeChat container data and `DYLD_INSERT_LIBRARIES` pointing at the bundled
///    key-capture dylib (`wxkeycap.dylib`).
/// 4. The dylib interposes `CCKeyDerivationPBKDF` and writes matching
///    256000-round password candidates to a private file in the container tmp.
/// 5. Validate each candidate with the SQLCipher first-page HMAC and return the
///    32-byte raw key. The temporary app, capture file and processes are removed.
enum TempCopyKeyCaptureService {
    private static let maxWaitSeconds: TimeInterval = 180

    static func capture(dbRoot: URL, log: @escaping (String) -> Void) async throws -> Data {
        let fm = FileManager.default
        let messageDB = dbRoot.appendingPathComponent("message/message_0.db")
        guard fm.fileExists(atPath: messageDB.path) else {
            throw AppError.decryptFailed("未找到 message/message_0.db，请确认微信账号数据目录")
        }
        let dbSalt = try CryptoService.readSalt(from: messageDB)
        guard dbSalt.count == 16 else {
            throw AppError.decryptFailed("无法读取数据库 salt（message_0.db 第一页）")
        }
        let saltHex = dbSalt.map { String(format: "%02x", $0) }.joined()

        guard let officialApp = locateWeChatApp() else {
            throw AppError.decryptFailed("未找到微信 App（/Applications/WeChat.app）")
        }
        guard let dylib = locateKeyCaptureDylib() else {
            throw AppError.decryptFailed("未找到 wxkeycap.dylib。请使用 build_app.sh 重新打包，或设置环境变量 WX_KEYCAP_DYLIB")
        }
        let containerData = locateContainerData(dbRoot: dbRoot)

        let workDir = fm.temporaryDirectory
            .appendingPathComponent("WeChatExporter-KeyCapture-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let copyApp = workDir.appendingPathComponent("WeChat.app", isDirectory: true)
        let copyProcessPattern = workDir.lastPathComponent
        let entitlementsFile = workDir.appendingPathComponent("entitlements.plist")
        let containerTmp = containerData.appendingPathComponent("tmp", isDirectory: true)
        try? fm.createDirectory(at: containerTmp, withIntermediateDirectories: true)
        let captureFile = containerTmp.appendingPathComponent("wxkeycap-\(UUID().uuidString).txt")

        var shouldReopenOfficial = false
        defer {
            try? fm.removeItem(at: captureFile)
            killCopyProcesses(pattern: copyProcessPattern)
            try? fm.removeItem(at: workDir)
            if shouldReopenOfficial {
                _ = try? runProcess("/usr/bin/open", ["-a", officialApp.path])
            }
        }

        log("检测到 SIP 已开启：使用临时微信副本抓取密钥（不修改官方微信，无需关闭 SIP）")
        log("正在退出官方微信，避免两个实例同时访问账号数据…")
        _ = try? runProcess("/usr/bin/killall", ["WeChat"])
        try await Task.sleep(nanoseconds: 2_000_000_000)
        if Task.isCancelled { throw CancellationError() }

        log("正在创建临时微信副本（APFS 克隆，仅位于临时目录）…")
        let ditto = try runProcess("/usr/bin/ditto", ["--noextattr", "--noqtn", officialApp.path, copyApp.path])
        guard ditto.status == 0 else {
            throw AppError.decryptFailed("复制微信 App 失败：\(cleanOutput(ditto.output))")
        }

        try writeEntitlements(to: entitlementsFile)
        log("正在为临时副本签名并注入抓密钥组件…")
        let codesign = try runProcess("/usr/bin/codesign", [
            "--force", "--deep", "--sign", "-",
            "--entitlements", entitlementsFile.path, copyApp.path
        ])
        guard codesign.status == 0 else {
            throw AppError.decryptFailed("临时副本签名失败：\(cleanOutput(codesign.output))")
        }

        try? fm.removeItem(at: captureFile)
        let homePath = containerData.path
        let openArgs = [
            "-n", "-a", copyApp.path,
            "--env", "CFFIXED_USER_HOME=\(homePath)",
            "--env", "HOME=\(homePath)",
            "--env", "DYLD_INSERT_LIBRARIES=\(dylib.path)",
            "--env", "WX_KEY_CAPTURE_OUT=\(captureFile.path)",
            "--env", "WX_KEY_CAPTURE_SALT=\(saltHex)",
        ]
        shouldReopenOfficial = true
        log("正在启动临时微信副本。若出现登录界面，请用手机扫码/确认登录；登录后会打开数据库并自动抓取密钥…")
        let openResult = try runProcess("/usr/bin/open", openArgs)
        guard openResult.status == 0 else {
            throw AppError.decryptFailed("启动临时微信副本失败：\(cleanOutput(openResult.output))")
        }

        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        var tested = Set<String>()
        var sawCandidate = false
        while Date() < deadline {
            if Task.isCancelled { throw CancellationError() }
            if let text = try? String(contentsOf: captureFile, encoding: .utf8) {
                for line in text.split(separator: "\n") {
                    if let rawKey = parseCandidate(
                        String(line),
                        expectedSaltHex: saltHex,
                        messageDB: messageDB,
                        tested: &tested,
                        sawCandidate: &sawCandidate
                    ) {
                        log("已从临时副本捕获并验证数据库密钥")
                        return rawKey
                    }
                }
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }

        if sawCandidate {
            throw AppError.decryptFailed("临时副本捕获到了 PBKDF2 候选，但未通过数据库首页 HMAC 校验。请确认微信已登录并同步到本地聊天记录后重试。")
        }
        throw AppError.decryptFailed("临时副本抓取密钥超时（\(Int(maxWaitSeconds)) 秒）。请在临时微信副本中完成扫码/确认登录；若只看到登录界面无法进入，请退出后重试。")
    }

    // MARK: - Candidate parsing / validation

    private static func parseCandidate(
        _ line: String,
        expectedSaltHex: String,
        messageDB: URL,
        tested: inout Set<String>,
        sawCandidate: inout Bool
    ) -> Data? {
        var pwdHex: String?
        var saltHex: String?
        for token in line.split(separator: " ") {
            if token.hasPrefix("pwd=") { pwdHex = String(token.dropFirst(4)) }
            if token.hasPrefix("salt=") { saltHex = String(token.dropFirst(5)) }
        }
        guard let pwdHex, pwdHex.count % 2 == 0, pwdHex.count >= 2 else { return nil }
        if let saltHex, saltHex.lowercased() != expectedSaltHex.lowercased() { return nil }
        sawCandidate = true
        if tested.contains(pwdHex) { return nil }
        tested.insert(pwdHex)
        guard let data = hexData(pwdHex), data.count == 32 else { return nil }
        guard CryptoService.validateRawKey(data, dbURL: messageDB) else { return nil }
        return data
    }

    private static func hexData(_ hex: String) -> Data? {
        let chars = Array(hex)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let byte = UInt8(String(chars[i...i + 1]), radix: 16) else { return nil }
            out.append(byte)
        }
        return out
    }

    // MARK: - Paths / entitlements

    private static func locateWeChatApp() -> URL? {
        let fm = FileManager.default
        let candidates: [URL] = [
            URL(fileURLWithPath: "/Applications/WeChat.app", isDirectory: true),
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tencent.xinWeChat")
        ].compactMap { $0 }
        for app in candidates {
            if fm.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/WeChat").path) {
                return app
            }
        }
        return nil
    }

    private static func locateContainerData(dbRoot: URL) -> URL {
        let fm = FileManager.default
        var url = dbRoot
        for _ in 0..<5 {
            url = url.deletingLastPathComponent()
            if url.lastPathComponent == "Data",
               fm.fileExists(atPath: url.appendingPathComponent("Documents/xwechat_files").path) {
                return url
            }
        }
        return fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.tencent.xinWeChat/Data", isDirectory: true)
    }

    private static func locateKeyCaptureDylib() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let env = ProcessInfo.processInfo.environment["WX_KEYCAP_DYLIB"], !env.isEmpty {
            candidates.append(URL(fileURLWithPath: env))
        }
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("wxkeycap.dylib"))
        }
        candidates.append(Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/wxkeycap.dylib"))
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("Sources/WXKeyCaptureDylib/wxkeycap.dylib"))
        for url in candidates where fm.isExecutableFile(atPath: url.path) || fm.fileExists(atPath: url.path) {
            if fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    private static func writeEntitlements(to url: URL) throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>com.apple.security.get-task-allow</key><true/>
            <key>com.apple.security.cs.allow-jit</key><true/>
            <key>com.apple.security.cs.disable-library-validation</key><true/>
            <key>com.apple.security.cs.allow-dyld-environment-variables</key><true/>
        </dict>
        </plist>
        """
        try plist.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: - Process helpers

    private static func runProcess(_ path: String, _ args: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    private static func cleanOutput(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.suffix(3).joined(separator: " | ")
    }

    private static func killCopyProcesses(pattern: String) {
        // Find processes whose command line contains the unique temporary work
        // directory name and ask them to exit, then force-kill survivors.
        // Never touches the official app.
        for signal in [SIGTERM, SIGKILL] {
            guard let result = try? runProcess("/usr/bin/pgrep", ["-f", pattern]) else { continue }
            for token in result.output.split(whereSeparator: { $0.isWhitespace }) {
                if let pid = Int32(token), pid != getpid() {
                    _ = kill(pid, signal)
                }
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
    }
}
