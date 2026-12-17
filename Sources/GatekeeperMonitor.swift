import AppKit
import Foundation

final class GatekeeperMonitor {
    static let predicate =
        "(process == \"runningboardd\" AND eventMessage CONTAINS \"Checking PreventLaunch:\") OR " +
        "(process == \"syspolicyd\" AND subsystem == \"com.apple.syspolicy.exec\" AND " +
        "(eventMessage CONTAINS \"Prompt shown\" OR eventMessage CONTAINS \"GK evaluateScanResult\" OR " +
        "eventMessage CONTAINS \"Adding Gatekeeper denial breadcrumb\" OR eventMessage CONTAINS \"Code evaluation completed:\"))"

    var onBlockedAppDetected: ((BlockedAppEvent) -> Void)?
    var onStatusChanged: ((Bool) -> Void)?

    private let queue = DispatchQueue(label: "com.aios.unquarantine.monitor")
    private let correlator = GatekeeperCorrelator(windowSeconds: 30)
    private let quarantineService = QuarantineService.shared

    private var process: Process?
    private var outputPipe: Pipe?
    private var lineBuffer = Data()
    private var isMonitoring = false
    private var retryDelay: TimeInterval = 1.0
    private var lastPromptedAtByPath: [String: Date] = [:]
    private let debounceSeconds: TimeInterval = 6.0
    private var activePromptHashes: Set<String> = []
    private var pendingAutoOpens: [String: (appPath: String, onTriggered: () -> Void)] = [:]

    var isRunning: Bool {
        queue.sync { isMonitoring }
    }

    func isGatekeeperPromptActive(pathHash: String?) -> Bool {
        guard let hash = pathHash else { return false }
        return queue.sync { activePromptHashes.contains(hash) }
    }

    /// Defers launching `appPath` until syspolicyd finishes the active Gatekeeper prompt for `pathHash`
    /// (i.e. right after the user clicks "完成" on the system Gatekeeper dialog).
    func scheduleOpenAfterPromptDismissed(pathHash: String, appPath: String, onTriggered: @escaping () -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if !self.activePromptHashes.contains(pathHash) {
                // Already dismissed right before we registered; open immediately.
                DispatchQueue.main.async {
                    QuarantineService.shared.openApplication(at: appPath, forceNewInstance: true)
                    onTriggered()
                }
                return
            }
            AppLogger.shared.log("Deferring launch of \(appPath) until Gatekeeper prompt (hash=\(pathHash)) is dismissed")
            self.pendingAutoOpens[pathHash] = (appPath: appPath, onTriggered: onTriggered)
        }
    }

    func cancelDeferredOpen(pathHash: String?) {
        guard let hash = pathHash else { return }
        queue.async { [weak self] in
            self?.pendingAutoOpens.removeValue(forKey: hash)
        }
    }

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        stop()
    }

    func start() {
        queue.async { [weak self] in
            guard let self = self, !self.isMonitoring else { return }
            self.isMonitoring = true
            self.retryDelay = 1.0
            self.spawnLogStream()
            DispatchQueue.main.async {
                self.onStatusChanged?(true)
            }
        }
    }

    func stop() {
        queue.sync {
            self.isMonitoring = false
            self.terminateCurrentProcess()
        }
        if Thread.isMainThread {
            self.onStatusChanged?(false)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.onStatusChanged?(false)
            }
        }
    }

    @objc private func handleSystemWake() {
        queue.async { [weak self] in
            guard let self = self, self.isMonitoring else { return }
            AppLogger.shared.log("System woke from sleep; restarting log stream")
            self.terminateCurrentProcess()
            self.retryDelay = 1.0
            self.spawnLogStream()
        }
    }

    private func terminateCurrentProcess() {
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        outputPipe = nil
        lineBuffer.removeAll(keepingCapacity: false)
    }

    private func spawnLogStream() {
        terminateCurrentProcess()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "stream",
            "--style", "ndjson",
            "--level", "default",
            "--predicate", Self.predicate
        ]

        let pipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = errPipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self = self else { return }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.queue.async {
                self.consumeOutputData(chunk)
            }
        }

        proc.terminationHandler = { [weak self] terminated in
            guard let self = self else { return }
            self.queue.async {
                guard self.isMonitoring, self.process === terminated else { return }
                let delay = self.retryDelay
                self.retryDelay = min(self.retryDelay * 2, 15.0)
                AppLogger.shared.log("log stream exited (status=\(terminated.terminationStatus)), restarting in \(delay)s", level: "WARN")
                self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self = self, self.isMonitoring else { return }
                    self.spawnLogStream()
                }
            }
        }

        do {
            try proc.run()
            self.process = proc
            self.outputPipe = pipe
            AppLogger.shared.log("Started Gatekeeper log stream (pid=\(proc.processIdentifier))")
        } catch {
            AppLogger.shared.log("Failed to start log stream: \(error.localizedDescription)", level: "ERROR")
            let delay = self.retryDelay
            self.retryDelay = min(self.retryDelay * 2, 15.0)
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, self.isMonitoring else { return }
                self.spawnLogStream()
            }
        }
    }

    private func consumeOutputData(_ chunk: Data) {
        lineBuffer.append(chunk)
        let newline = Data([0x0A])
        while let range = lineBuffer.range(of: newline) {
            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<range.lowerBound)
            lineBuffer.removeSubrange(lineBuffer.startIndex..<range.upperBound)
            if let line = String(data: lineData, encoding: .utf8) {
                handleLine(line)
            }
        }
    }

    private func handleLine(_ line: String) {
        guard let event = GatekeeperLogParser.parseNDJSONLine(line) else { return }

        switch event {
        case .preventLaunch(let exPath, let appPath):
            correlator.recordLaunch(executablePath: exPath, appPath: appPath)

        case .scanResult(let scan):
            correlator.recordScanResult(scan)

        case .promptShown(let prompt):
            if let hash = prompt.pathHash {
                activePromptHashes.insert(hash)
            }
            AppLogger.shared.log("Gatekeeper prompt detected: code=\(prompt.promptCode), pathHash=\(prompt.pathHash ?? "nil"), bundleId=\(prompt.bundleId ?? "nil")")
            resolveAndNotify(prompt: prompt)

        case .promptCompleted(let pathHash):
            handlePromptCompleted(pathHash: pathHash)
        }
    }

    private func handlePromptCompleted(pathHash: String?) {
        let hashesToTrigger: [String]
        if let hash = pathHash {
            activePromptHashes.remove(hash)
            hashesToTrigger = pendingAutoOpens[hash] != nil ? [hash] : []
        } else {
            // `Code evaluation completed:` has no pathHash; if a single prompt was active, trigger it.
            if activePromptHashes.count == 1, let only = activePromptHashes.first {
                activePromptHashes.remove(only)
                hashesToTrigger = pendingAutoOpens[only] != nil ? [only] : []
            } else {
                hashesToTrigger = []
            }
        }

        for hash in hashesToTrigger {
            guard let pending = pendingAutoOpens.removeValue(forKey: hash) else { continue }
            AppLogger.shared.log("Gatekeeper prompt dismissed (hash=\(hash)); launching \(pending.appPath) in 0.45s")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                if FileManager.default.fileExists(atPath: pending.appPath) {
                    QuarantineService.shared.openApplication(at: pending.appPath, forceNewInstance: true) { error in
                        if let error = error {
                            AppLogger.shared.log("Deferred launch failed for \(pending.appPath): \(error.localizedDescription)", level: "ERROR")
                        }
                    }
                } else {
                    AppLogger.shared.log("Skipped deferred launch because app was moved/trashed: \(pending.appPath)", level: "WARN")
                }
                pending.onTriggered()
            }
        }
    }

    private func resolveAndNotify(prompt: GatekeeperPromptLog) {
        let resolvedPath = correlator.resolveAppPath(
            for: prompt,
            hasQuarantine: { [weak self] path in
                self?.quarantineService.hasQuarantineAttribute(at: path) ?? false
            },
            urlsForBundleId: { bundleId in
                NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleId).map(\.path)
            },
            fallbackRecentQuarantined: { [weak self] in
                self?.quarantineService.findRecentlyAccessedQuarantinedApp(withinSeconds: 20)
            }
        )

        guard let appPath = resolvedPath else {
            AppLogger.shared.log("Gatekeeper prompt detected, but could not resolve quarantined app path.", level: "WARN")
            return
        }

        guard FileManager.default.fileExists(atPath: appPath) else {
            AppLogger.shared.log("Resolved path does not exist: \(appPath)", level: "WARN")
            return
        }

        // Verify quarantine attribute is actually present (so xattr -r -d com.apple.quarantine is meaningful).
        guard quarantineService.hasQuarantineAttribute(at: appPath) else {
            AppLogger.shared.log("Skipping \(appPath): com.apple.quarantine not present")
            return
        }

        // Debounce duplicate prompts for the same app.
        let now = Date()
        if let lastTime = lastPromptedAtByPath[appPath], now.timeIntervalSince(lastTime) < debounceSeconds {
            AppLogger.shared.log("Debounced duplicate Gatekeeper alert for \(appPath)")
            return
        }
        lastPromptedAtByPath[appPath] = now

        // Assess Gatekeeper status off-thread before showing UI.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let assessment = self.quarantineService.assessGatekeeper(at: appPath)
            let isReadOnly = self.quarantineService.isOnReadOnlyVolume(path: appPath)
            let appName = ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
            let bundleId = prompt.bundleId ?? Bundle(path: appPath)?.bundleIdentifier

            // If spctl says accepted (e.g. normal notarized first-launch prompt), skip auto-popup!
            if case .accepted = assessment {
                AppLogger.shared.log("Skipping \(appPath): spctl assessment accepted (\(assessment.detailText))")
                return
            }

            let blockedEvent = BlockedAppEvent(
                appPath: appPath,
                appName: appName,
                bundleIdentifier: bundleId,
                pathHash: prompt.pathHash,
                promptCode: prompt.promptCode,
                detectedAt: now,
                assessment: assessment,
                isReadOnlyVolume: isReadOnly
            )

            AppLogger.shared.log("Dispatching popup for \(appPath) (readOnly=\(isReadOnly), assessment=\(assessment.detailText))")
            DispatchQueue.main.async {
                self.onBlockedAppDetected?(blockedEvent)
            }
        }
    }
}
