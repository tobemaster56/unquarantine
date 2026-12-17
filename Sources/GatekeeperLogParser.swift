import Foundation

struct LaunchAttempt: Equatable {
    let executablePath: String
    let appPath: String
    let bundleId: String?
    let timestamp: Date
}

struct GatekeeperPromptLog: Equatable {
    let promptCode: Int
    let promptFlags: String
    let pathHash: String?
    let teamId: String?
    let signingId: String?
    let bundleId: String?
    let timestamp: Date
}

struct GatekeeperScanLog: Equatable {
    let scanResult: Int
    let pathHash: String?
    let bundleId: String?
    let timestamp: Date
}

enum ParsedLogEvent: Equatable {
    case preventLaunch(executablePath: String, appPath: String)
    case scanResult(GatekeeperScanLog)
    case promptShown(GatekeeperPromptLog)
    case promptCompleted(pathHash: String?)
}

struct NDJSONLogEntry: Decodable {
    let eventType: String?
    let processImagePath: String?
    let subsystem: String?
    let eventMessage: String?
}

enum GatekeeperLogParser {
    /// Parses one NDJSON line emitted by `/usr/bin/log stream --style ndjson`.
    static func parseNDJSONLine(_ line: String, now: Date = Date()) -> ParsedLogEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else {
            return nil
        }
        guard let entry = try? JSONDecoder().decode(NDJSONLogEntry.self, from: data) else {
            return nil
        }
        guard entry.eventType == "logEvent", let message = entry.eventMessage else {
            return nil
        }
        let processName = ((entry.processImagePath ?? "") as NSString).lastPathComponent
        return parseMessage(processName: processName, message: message, now: now)
    }

    static func parseMessage(processName: String, message: String, now: Date = Date()) -> ParsedLogEvent? {
        if processName == "runningboardd" {
            if let exPath = extractPreventLaunchPath(from: message) {
                let appPath = extractAppBundlePath(fromExecutablePath: exPath) ?? exPath
                return .preventLaunch(executablePath: exPath, appPath: appPath)
            }
            return nil
        }

        if processName == "syspolicyd" {
            if message.contains("Prompt shown"), let prompt = parsePromptShown(from: message, now: now) {
                return .promptShown(prompt)
            }
            if message.contains("Adding Gatekeeper denial breadcrumb") {
                let pathHash = extractParenthesizedField("path", from: message)
                return .promptCompleted(pathHash: pathHash)
            }
            if message.contains("Code evaluation completed:") {
                return .promptCompleted(pathHash: nil)
            }
            if message.contains("GK evaluateScanResult:"), let scan = parseScanResult(from: message, now: now) {
                return .scanResult(scan)
            }
        }

        return nil
    }

    /// Extracts `exPath` from:
    /// `Checking PreventLaunch: global:0 exPath:/Applications/newtype Workstation.app/Contents/MacOS/newtype Workstation predicates:(null) allow:(null)`
    static func extractPreventLaunchPath(from message: String) -> String? {
        guard let exRange = message.range(of: "exPath:") else { return nil }
        let afterExPath = message[exRange.upperBound...]
        let endIdx: String.Index
        if let predRange = afterExPath.range(of: " predicates:") {
            endIdx = predRange.lowerBound
        } else if let allowRange = afterExPath.range(of: " allow:") {
            endIdx = allowRange.lowerBound
        } else {
            endIdx = afterExPath.endIndex
        }
        let path = String(afterExPath[..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty || path == "(null)" ? nil : path
    }

    /// Walks path components from root to return the outermost `.app` bundle path.
    /// Example: `/Applications/Foo.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper` -> `/Applications/Foo.app`
    static func extractAppBundlePath(fromExecutablePath path: String) -> String? {
        let components = (path as NSString).pathComponents
        var built: [String] = []
        for component in components {
            built.append(component)
            if component.hasSuffix(".app") {
                return NSString.path(withComponents: built)
            }
        }
        return nil
    }

    /// Parses:
    /// `Prompt shown (6, 0), waiting for response: PST: (path: 8d1d7d02698d59ea), (team: (null)), (id: pro.newtype.workstation), (bundle_id: pro.newtype.workstation)`
    static func parsePromptShown(from message: String, now: Date = Date()) -> GatekeeperPromptLog? {
        guard let openParen = message.range(of: "Prompt shown (") else { return nil }
        let afterOpen = message[openParen.upperBound...]
        guard let closeParen = afterOpen.firstIndex(of: ")") else { return nil }
        let codeParts = afterOpen[..<closeParen].split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard let firstPart = codeParts.first, let code = Int(firstPart) else { return nil }
        let flags = codeParts.count > 1 ? codeParts[1] : "0"

        let pathHash = extractParenthesizedField("path", from: message)
        let teamId = extractParenthesizedField("team", from: message)
        let signingId = extractParenthesizedField("id", from: message)
        let rawBundleId = extractParenthesizedField("bundle_id", from: message)
        let bundleId = (rawBundleId == "NOT_A_BUNDLE") ? nil : rawBundleId

        return GatekeeperPromptLog(
            promptCode: code,
            promptFlags: flags,
            pathHash: pathHash,
            teamId: teamId,
            signingId: signingId,
            bundleId: bundleId,
            timestamp: now
        )
    }

    /// Parses:
    /// `GK evaluateScanResult: 0, PST: (path: 8d1d7d02698d59ea), (team: (null)), (id: pro.newtype.workstation), (bundle_id: pro.newtype.workstation), ...`
    static func parseScanResult(from message: String, now: Date = Date()) -> GatekeeperScanLog? {
        guard let prefix = message.range(of: "GK evaluateScanResult:") else { return nil }
        let after = message[prefix.upperBound...].trimmingCharacters(in: .whitespaces)
        let codeStr = after.prefix { $0.isNumber || $0 == "-" }
        guard let scanResult = Int(codeStr) else { return nil }

        let pathHash = extractParenthesizedField("path", from: message)
        let rawBundleId = extractParenthesizedField("bundle_id", from: message)
        let bundleId = (rawBundleId == "NOT_A_BUNDLE") ? nil : rawBundleId

        return GatekeeperScanLog(
            scanResult: scanResult,
            pathHash: pathHash,
            bundleId: bundleId,
            timestamp: now
        )
    }

    /// Extracts `<value>` from `(<key>: <value>)`, handling nested `(null)` cleanly.
    static func extractParenthesizedField(_ key: String, from message: String) -> String? {
        let token = "(\(key): "
        guard let start = message.range(of: token) else { return nil }
        let remainder = message[start.upperBound...]

        if remainder.hasPrefix("(null))") {
            return nil
        }

        // Track balanced parentheses in case a value contains parens.
        var depth = 1
        var idx = remainder.startIndex
        while idx < remainder.endIndex {
            let ch = remainder[idx]
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth == 0 {
                    let value = String(remainder[..<idx]).trimmingCharacters(in: .whitespaces)
                    return value.isEmpty || value == "(null)" ? nil : value
                }
            }
            idx = remainder.index(after: idx)
        }
        return nil
    }
}

/// Correlates `runningboardd` PreventLaunch paths with `syspolicyd` Gatekeeper prompts.
final class GatekeeperCorrelator {
    private var recentLaunches: [LaunchAttempt] = []
    private var pathHashToAppPath: [String: String] = [:]
    private var pathHashToBundleId: [String: String] = [:]
    private let windowSeconds: TimeInterval

    init(windowSeconds: TimeInterval = 30) {
        self.windowSeconds = windowSeconds
    }

    func recordLaunch(executablePath: String, appPath: String, bundleId: String? = nil, at timestamp: Date = Date()) {
        pruneOldLaunches(now: timestamp)
        let resolvedBundleId = bundleId ?? (appPath.hasSuffix(".app") ? Bundle(path: appPath)?.bundleIdentifier : nil)
        recentLaunches.append(LaunchAttempt(
            executablePath: executablePath,
            appPath: appPath,
            bundleId: resolvedBundleId,
            timestamp: timestamp
        ))
    }

    func recordScanResult(_ scan: GatekeeperScanLog) {
        if let hash = scan.pathHash, let bid = scan.bundleId {
            pathHashToBundleId[hash] = bid
        }
    }

    func resolveAppPath(
        for prompt: GatekeeperPromptLog,
        hasQuarantine: (String) -> Bool,
        urlsForBundleId: (String) -> [String],
        fallbackRecentQuarantined: () -> String?
    ) -> String? {
        pruneOldLaunches(now: prompt.timestamp)

        let effectiveBundleId = prompt.bundleId ?? (prompt.pathHash.flatMap { pathHashToBundleId[$0] })

        // Layer 1: Exact bundle_id match among recent runningboardd launches (most accurate if multiple copies exist).
        if let bid = effectiveBundleId {
            if let matched = recentLaunches.reversed().first(where: { $0.bundleId == bid && hasQuarantine($0.appPath) }) {
                remember(pathHash: prompt.pathHash, appPath: matched.appPath)
                return matched.appPath
            }
        }

        // Layer 2: Most recent quarantined .app launch from runningboardd (handles repeated launches where bundle_id is null).
        if let matched = recentLaunches.reversed().first(where: {
            $0.appPath.hasSuffix(".app") && hasQuarantine($0.appPath)
        }) {
            remember(pathHash: prompt.pathHash, appPath: matched.appPath)
            return matched.appPath
        }

        // Layer 3: Bundle ID lookup via LaunchServices / NSWorkspace.
        if let bid = effectiveBundleId {
            let candidates = urlsForBundleId(bid)
            if let quarantined = candidates.first(where: hasQuarantine) {
                remember(pathHash: prompt.pathHash, appPath: quarantined)
                return quarantined
            }
            if let first = candidates.first {
                remember(pathHash: prompt.pathHash, appPath: first)
                return first
            }
        }

        // Layer 4: Previously resolved pathHash cache.
        if let hash = prompt.pathHash, let cached = pathHashToAppPath[hash], hasQuarantine(cached) {
            return cached
        }

        // Layer 5: Any recent quarantined non-.app executable from runningboardd.
        if let matched = recentLaunches.reversed().first(where: { hasQuarantine($0.appPath) }) {
            remember(pathHash: prompt.pathHash, appPath: matched.appPath)
            return matched.appPath
        }

        // Layer 6: Filesystem fallback (recently accessed quarantined .app in standard folders).
        if let fallback = fallbackRecentQuarantined() {
            remember(pathHash: prompt.pathHash, appPath: fallback)
            return fallback
        }

        return nil
    }

    private func remember(pathHash: String?, appPath: String) {
        if let hash = pathHash {
            pathHashToAppPath[hash] = appPath
        }
    }

    private func pruneOldLaunches(now: Date) {
        recentLaunches.removeAll { now.timeIntervalSince($0.timestamp) > windowSeconds }
    }
}
