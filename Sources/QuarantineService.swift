import AppKit
import Darwin
import Foundation

enum AppManagementPermissionStatus: Equatable {
    case granted
    case denied
    case unknown
}

final class QuarantineService {
    static let shared = QuarantineService()
    private static let quarantineAttr = "com.apple.quarantine"
    private static let probeAttr = "com.aios.unquarantine.perm.probe"
    static let launchAgentLabel = "com.aios.unquarantine"

    private init() {}

    /// Non-destructively checks whether this app has macOS "App Management"
    /// (`kTCCServiceSystemPolicyAppBundles`) permission by calling `removexattr`
    /// for a non-existent attribute name on a user-owned third-party app bundle.
    /// - If TCC denies access: returns EPERM (1) before checking attribute existence.
    /// - If TCC allows access: returns ENOATTR (93) without modifying any file.
    func checkAppManagementPermission() -> AppManagementPermissionStatus {
        let uid = getuid()
        let selfPath = Bundle.main.bundleURL.standardizedFileURL.path
        let fm = FileManager.default
        let searchDirs = [
            "/Applications",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications")
        ]

        for dir in searchDirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items.sorted() where item.hasSuffix(".app") {
                let appPath = (dir as NSString).appendingPathComponent(item)
                let stdAppPath = URL(fileURLWithPath: appPath).standardizedFileURL.path
                if stdAppPath == selfPath || item == "Unquarantine.app" {
                    continue
                }
                let infoPlist = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
                var st = stat()
                if stat(infoPlist, &st) == 0 && st.st_uid == uid {
                    errno = 0
                    let rc = removexattr(infoPlist, Self.probeAttr, XATTR_NOFOLLOW)
                    let err = errno
                    if rc == 0 || err == ENOATTR {
                        return .granted
                    }
                    if err == EPERM || err == EACCES {
                        return .denied
                    }
                }
            }
        }
        return .unknown
    }

    /// Opens System Settings -> Privacy & Security -> App Management.
    func openAppManagementSettings() {
        // Trigger a benign probe first so macOS registers Unquarantine in the App Management list.
        _ = checkAppManagementPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Checks whether the bundle or its main executable carries `com.apple.quarantine`.
    func hasQuarantineAttribute(at path: String) -> Bool {
        if hasXattr(path: path, name: Self.quarantineAttr) {
            return true
        }
        // Also check main executable inside .app bundle just in case top-level was partially cleared.
        if path.hasSuffix(".app"),
           let bundle = Bundle(path: path),
           let execPath = bundle.executablePath,
           hasXattr(path: execPath, name: Self.quarantineAttr) {
            return true
        }
        return false
    }

    /// Returns true if `com.apple.quarantine` is present AND the user-approved bit (0x0040) is NOT set.
    func hasUnapprovedQuarantine(at path: String) -> Bool {
        if let raw = readXattrString(path: path, name: Self.quarantineAttr) {
            let prefix = raw.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
            if let flags = UInt32(prefix, radix: 16) {
                if (flags & 0x0040) == 0 {
                    return true
                }
            } else {
                return true
            }
        }
        if path.hasSuffix(".app"),
           let bundle = Bundle(path: path),
           let execPath = bundle.executablePath,
           let raw = readXattrString(path: execPath, name: Self.quarantineAttr) {
            let prefix = raw.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
            if let flags = UInt32(prefix, radix: 16) {
                return (flags & 0x0040) == 0
            }
            return true
        }
        return false
    }

    private func hasXattr(path: String, name: String) -> Bool {
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        return size >= 0
    }

    private func readXattrString(path: String, name: String) -> String? {
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let readBytes = data.withUnsafeMutableBytes { buf in
            getxattr(path, name, buf.baseAddress, size, 0, XATTR_NOFOLLOW)
        }
        guard readBytes > 0 else { return nil }
        return String(data: data.prefix(readBytes), encoding: .utf8)
    }

    /// Returns true if the path resides on a read-only mounted volume (e.g., an uncopied .dmg).
    func isOnReadOnlyVolume(path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        if let values = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           let isReadOnly = values.volumeIsReadOnly {
            return isReadOnly
        }
        return false
    }

    /// Runs `spctl --assess --type execute --verbose` to evaluate Gatekeeper status.
    func assessGatekeeper(at path: String) -> GatekeeperAssessment {
        let result = runProcess("/usr/sbin/spctl", arguments: ["--assess", "--type", "execute", "--verbose", path], timeout: 10)
        let combined = [result.stdout, result.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        let lower = combined.lowercased()
        if result.exitCode == 0 {
            return .accepted(detail: combined.isEmpty ? "accepted" : combined)
        }
        if lower.contains("malware") || lower.contains("xprotect") || lower.contains("revoked") {
            return .malwareWarning(detail: combined)
        }
        if lower.contains("rejected") || result.exitCode != 0 {
            return .rejected(detail: combined.isEmpty ? "rejected" : combined)
        }
        return .unknown(detail: combined)
    }

    /// Removes `com.apple.quarantine` recursively using `/usr/bin/xattr -r -d com.apple.quarantine <path>`.
    func removeQuarantine(at path: String) -> Result<Void, QuarantineError> {
        guard FileManager.default.fileExists(atPath: path) else {
            return .failure(.notFound(path))
        }
        if isOnReadOnlyVolume(path: path) {
            return .failure(.readOnlyVolume(path))
        }

        let result = runProcess("/usr/bin/xattr", arguments: ["-r", "-d", Self.quarantineAttr, path], timeout: 60)
        if result.exitCode == 0 {
            return .success(())
        }

        let errMsg = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = errMsg.lowercased()
        if lower.contains("permission denied") || lower.contains("operation not permitted") {
            let firstLine = errMsg.split(separator: "\n").first.map(String.init) ?? errMsg
            AppLogger.shared.log("xattr EPERM for \(path): \(firstLine)", level: "WARN")
            return .failure(.permissionDenied(firstLine))
        }
        // If quarantine was already gone (No such xattr), treat as success if attribute is no longer present.
        if !hasQuarantineAttribute(at: path) {
            return .success(())
        }
        return .failure(.commandFailed(result.exitCode, errMsg.isEmpty ? "未知错误" : errMsg))
    }

    /// Fallback when the app is owned by root: prompts for macOS administrator credentials via AppleScript.
    func removeQuarantineWithAdminPrivileges(at path: String) -> Result<Void, QuarantineError> {
        guard FileManager.default.fileExists(atPath: path) else {
            return .failure(.notFound(path))
        }
        if isOnReadOnlyVolume(path: path) {
            return .failure(.readOnlyVolume(path))
        }

        let shellCmd = "/usr/bin/xattr -r -d \(Self.quarantineAttr) \(ShellEscaper.shellQuote(path))"
        let scriptSource = "do shell script \(ShellEscaper.appleScriptStringLiteral(shellCmd)) with administrator privileges"

        var errorInfo: NSDictionary?
        guard let script = NSAppleScript(source: scriptSource) else {
            return .failure(.commandFailed(-1, "无法初始化 AppleScript"))
        }
        _ = script.executeAndReturnError(&errorInfo)
        if let err = errorInfo {
            let errNum = (err[NSAppleScript.errorNumber] as? Int) ?? -1
            if errNum == -128 {
                return .failure(.userCancelledAdmin)
            }
            let message = (err[NSAppleScript.errorMessage] as? String) ?? "管理员权限执行失败"
            return .failure(.commandFailed(Int32(errNum), message))
        }
        return .success(())
    }

    /// Opens the application after unquarantining.
    /// Uses `createsNewApplicationInstance = true` when requested so LaunchServices does not
    /// try to activate an existing Gatekeeper-frozen PID that is waiting to be killed by syspolicyd.
    func openApplication(at path: String, forceNewInstance: Bool = false, completion: ((Error?) -> Void)? = nil) {
        let url = URL(fileURLWithPath: path)
        if forceNewInstance {
            // Terminate any stuck unlaunched process for this bundle (frozen at Gatekeeper check).
            let targetPath = url.standardizedFileURL.path
            for running in NSWorkspace.shared.runningApplications {
                if running.bundleURL?.standardizedFileURL.path == targetPath, !running.isFinishedLaunching {
                    running.forceTerminate()
                }
            }
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = forceNewInstance
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            DispatchQueue.main.async {
                completion?(error)
            }
        }
    }

    /// Scans `/Applications` and `~/Applications` for unapproved quarantined apps that fail Gatekeeper assessment.
    func scanBlockedQuarantinedApps() -> [BlockedAppEvent] {
        let dirs = [
            "/Applications",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications")
        ]
        let fm = FileManager.default
        var candidates: [(name: String, path: String)] = []

        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let fullPath = (dir as NSString).appendingPathComponent(item)
                if hasUnapprovedQuarantine(at: fullPath) {
                    candidates.append(((item as NSString).deletingPathExtension, fullPath))
                }
            }
        }

        guard !candidates.isEmpty else { return [] }

        let lock = NSLock()
        var results: [BlockedAppEvent] = []
        DispatchQueue.concurrentPerform(iterations: candidates.count) { idx in
            let item = candidates[idx]
            let assessment = self.assessGatekeeper(at: item.path)
            if assessment.isBlocked {
                let bundleId = Bundle(path: item.path)?.bundleIdentifier
                let event = BlockedAppEvent(
                    appPath: item.path,
                    appName: item.name,
                    bundleIdentifier: bundleId,
                    pathHash: nil,
                    promptCode: nil,
                    detectedAt: Date(),
                    assessment: assessment,
                    isReadOnlyVolume: self.isOnReadOnlyVolume(path: item.path)
                )
                lock.lock()
                results.append(event)
                lock.unlock()
            }
        }

        return results.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    /// Finds candidate quarantined `.app` bundles by inspecting common app folders ordered by most recent access time.
    func findRecentlyAccessedQuarantinedApp(withinSeconds window: TimeInterval = 30) -> String? {
        let dirs = [
            "/Applications",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
            (NSHomeDirectory() as NSString).appendingPathComponent("Downloads"),
            (NSHomeDirectory() as NSString).appendingPathComponent("Desktop")
        ]
        let fm = FileManager.default
        let now = Date()
        var bestCandidate: (path: String, accessDate: Date)?

        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                let fullPath = (dir as NSString).appendingPathComponent(item)
                guard hasQuarantineAttribute(at: fullPath) else { continue }

                // Check Info.plist or bundle atime to see which app was just touched by LaunchServices.
                let infoPlist = (fullPath as NSString).appendingPathComponent("Contents/Info.plist")
                let checkPath = fm.fileExists(atPath: infoPlist) ? infoPlist : fullPath
                var st = stat()
                if stat(checkPath, &st) == 0 {
                    let atime = Date(timeIntervalSince1970: TimeInterval(st.st_atimespec.tv_sec) + TimeInterval(st.st_atimespec.tv_nsec) / 1e9)
                    let age = now.timeIntervalSince(atime)
                    if age >= -5 && age <= window {
                        if bestCandidate == nil || atime > bestCandidate!.accessDate {
                            bestCandidate = (fullPath, atime)
                        }
                    }
                }
            }
        }
        return bestCandidate?.path
    }

    // MARK: - LaunchAgent (Auto-start at Login)

    var launchAgentURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/LaunchAgents/\(Self.launchAgentLabel).plist")
    }

    var isLaunchAtLoginEnabled: Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    func setLaunchAtLogin(enabled: Bool) throws {
        let fm = FileManager.default
        let plistURL = launchAgentURL
        let uid = getuid()

        if enabled {
            let execPath = Bundle.main.executablePath ?? CommandLine.arguments[0]
            let agentsDir = plistURL.deletingLastPathComponent()
            try fm.createDirectory(at: agentsDir, withIntermediateDirectories: true)

            let plist: [String: Any] = [
                "Label": Self.launchAgentLabel,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false,
                "ProcessType": "Interactive",
                "StandardOutPath": "\(NSHomeDirectory())/Library/Logs/Unquarantine.log",
                "StandardErrorPath": "\(NSHomeDirectory())/Library/Logs/Unquarantine.log"
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } else {
            _ = runProcess("/bin/launchctl", arguments: ["bootout", "gui/\(uid)/\(Self.launchAgentLabel)"], timeout: 5)
            if fm.fileExists(atPath: plistURL.path) {
                try fm.removeItem(at: plistURL)
            }
        }
    }

    // MARK: - Process Helper

    struct ProcessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    func runProcess(_ launchPath: String, arguments: [String], timeout: TimeInterval) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        do {
            try process.run()
        } catch {
            return ProcessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()
        _ = group.wait(timeout: .now() + 2)

        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
