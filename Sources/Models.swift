import Foundation

enum GatekeeperAssessment: Equatable {
    case accepted(detail: String)
    case rejected(detail: String)
    case malwareWarning(detail: String)
    case unknown(detail: String)

    var isBlocked: Bool {
        switch self {
        case .rejected, .malwareWarning:
            return true
        case .accepted, .unknown:
            return false
        }
    }

    var isMalwareWarning: Bool {
        if case .malwareWarning = self { return true }
        return false
    }

    var detailText: String {
        switch self {
        case .accepted(let d), .rejected(let d), .malwareWarning(let d), .unknown(let d):
            return d
        }
    }
}

struct BlockedAppEvent: Equatable {
    let appPath: String
    let appName: String
    let bundleIdentifier: String?
    let pathHash: String?
    let promptCode: Int?
    let detectedAt: Date
    let assessment: GatekeeperAssessment
    let isReadOnlyVolume: Bool

    var commandPreview: String {
        return "xattr -r -d com.apple.quarantine \(ShellEscaper.shellQuote(appPath))"
    }
}

enum UnquarantineOutcome: String {
    case removedAndOpened = "已解除并打开"
    case removedOnly = "已解除隔离"
    case ignored = "已忽略"
    case failed = "执行失败"
}

struct HistoryRecord {
    let appName: String
    let appPath: String
    let timestamp: Date
    let outcome: UnquarantineOutcome
}

enum QuarantineError: LocalizedError {
    case notFound(String)
    case readOnlyVolume(String)
    case permissionDenied(String)
    case commandFailed(Int32, String)
    case userCancelledAdmin

    var errorDescription: String? {
        switch self {
        case .notFound(let path):
            return "找不到应用路径：\(path)"
        case .readOnlyVolume(let path):
            return "应用位于只读磁盘映像中（\(path)），请先将其拖入「应用程序」文件夹后再解除隔离。"
        case .permissionDenied:
            return "权限不足：请授予 Unquarantine「App 管理」权限，或使用管理员权限重试。"
        case .commandFailed(let code, let detail):
            return "命令执行失败（退出码 \(code)）：\(detail)"
        case .userCancelledAdmin:
            return "已取消管理员授权。"
        }
    }
}

enum ShellEscaper {
    /// Safely quotes a string for POSIX sh/zsh single-quoted arguments.
    static func shellQuote(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "'", with: "'\"'\"'")
        return "'\(escaped)'"
    }

    /// Escapes a string to be embedded inside an AppleScript double-quoted string literal.
    static func appleScriptStringLiteral(_ value: String) -> String {
        var result = value.replacingOccurrences(of: "\\", with: "\\\\")
        result = result.replacingOccurrences(of: "\"", with: "\\\"")
        result = result.replacingOccurrences(of: "\n", with: "\\n")
        result = result.replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(result)\""
    }
}
