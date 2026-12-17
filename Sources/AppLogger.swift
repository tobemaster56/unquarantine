import Foundation

final class AppLogger {
    static let shared = AppLogger()
    let logFileURL: URL
    private let queue = DispatchQueue(label: "com.aios.unquarantine.logger")
    private let dateFormatter: ISO8601DateFormatter

    private init() {
        let logsDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs")
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        logFileURL = logsDir.appendingPathComponent("Unquarantine.log")
        dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        dateFormatter.timeZone = .current
    }

    func log(_ message: String, level: String = "INFO") {
        let line = "[\(dateFormatter.string(from: Date()))] [\(level)] \(message)\n"
        queue.async { [logFileURL] in
            if let data = line.data(using: .utf8) {
                if FileManager.default.fileExists(atPath: logFileURL.path) {
                    // Trim log file if it exceeds 2 MB.
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: logFileURL.path),
                       let size = attrs[.size] as? UInt64, size > 2_000_000 {
                        try? data.write(to: logFileURL, options: .atomic)
                        return
                    }
                    if let handle = try? FileHandle(forWritingTo: logFileURL) {
                        defer { try? handle.close() }
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: data)
                    }
                } else {
                    try? data.write(to: logFileURL, options: .atomic)
                }
            }
        }
    }
}
