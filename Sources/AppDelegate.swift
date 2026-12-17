import AppKit
import Foundation
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let monitor = GatekeeperMonitor()
    private var activeControllers: [String: PromptWindowController] = [:]
    private var permissionGuideController: PermissionGuideWindowController?
    private var history: [HistoryRecord] = []
    private var isScanning = false
    private let maxHistoryCount = 12
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Single-instance check: avoid duplicate menu bar icons.
        if let bundleId = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                AppLogger.shared.log("Another Unquarantine instance is already running; exiting duplicate.")
                NSApp.terminate(nil)
                return
            }
        }

        setupSignalHandlers()
        setupStatusBar()
        setupMonitor()
        monitor.start()
        AppLogger.shared.log("Unquarantine started.")
        checkInitialPermissions()
    }

    private func checkInitialPermissions() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let status = QuarantineService.shared.checkAppManagementPermission()
            AppLogger.shared.log("Initial App Management permission check: \(status)")
            if status == .denied {
                DispatchQueue.main.async {
                    self?.showPermissionGuide()
                }
            }
        }
    }

    @objc private func showPermissionGuide() {
        if let existing = permissionGuideController {
            existing.showFloating()
            return
        }
        let guide = PermissionGuideWindowController { [weak self] in
            self?.permissionGuideController = nil
        }
        permissionGuideController = guide
        guide.showFloating()
    }

    private func setupSignalHandlers() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.monitor.stop()
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        AppLogger.shared.log("Unquarantine terminated.")
    }

    /// Supports dragging `.app` bundles onto `Unquarantine.app`.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            presentManualPrompt(for: url.path)
        }
    }

    // MARK: - Status Bar

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon(isRunning: true)

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func updateStatusIcon(isRunning: Bool) {
        guard let button = statusItem.button else { return }
        let symbolName = isRunning ? "lock.shield" : "lock.slash"
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Unquarantine") {
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let configured = img.withSymbolConfiguration(config) ?? img
            configured.isTemplate = true
            button.image = configured
        } else {
            button.title = isRunning ? "UQ" : "UQ⏸"
        }
        button.toolTip = isRunning
            ? "Unquarantine：正在监听未公证应用拦截"
            : "Unquarantine：已暂停监听"
    }

    // MARK: - Monitor

    private func setupMonitor() {
        monitor.onStatusChanged = { [weak self] running in
            self?.updateStatusIcon(isRunning: running)
        }

        monitor.onBlockedAppDetected = { [weak self] event in
            self?.presentPrompt(for: event)
        }
    }

    private func presentPrompt(for event: BlockedAppEvent) {
        if let existing = activeControllers[event.appPath] {
            existing.showFloating()
            return
        }

        let controller = PromptWindowController(
            event: event,
            isSystemPromptActive: { [weak self] in
                self?.monitor.isGatekeeperPromptActive(pathHash: event.pathHash) ?? false
            },
            scheduleDeferredOpen: { [weak self] onTriggered in
                guard let self = self, let hash = event.pathHash else {
                    QuarantineService.shared.openApplication(at: event.appPath, forceNewInstance: true)
                    onTriggered()
                    return
                }
                self.monitor.scheduleOpenAfterPromptDismissed(
                    pathHash: hash,
                    appPath: event.appPath,
                    onTriggered: onTriggered
                )
            },
            cancelDeferredOpen: { [weak self] in
                self?.monitor.cancelDeferredOpen(pathHash: event.pathHash)
            }
        ) { [weak self] outcome in
            guard let self = self else { return }
            self.activeControllers.removeValue(forKey: event.appPath)
            self.recordHistory(appName: event.appName, appPath: event.appPath, outcome: outcome)
        }
        activeControllers[event.appPath] = controller
        controller.showFloating()
    }

    private func recordHistory(appName: String, appPath: String, outcome: UnquarantineOutcome) {
        let entry = HistoryRecord(appName: appName, appPath: appPath, timestamp: Date(), outcome: outcome)
        history.insert(entry, at: 0)
        if history.count > maxHistoryCount {
            history.removeLast(history.count - maxHistoryCount)
        }
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()

        let running = monitor.isRunning
        let statusTitle = running ? "● 监听中 · 自动检测未公证应用" : "○ 已暂停监听"
        let statusHeader = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusHeader.isEnabled = false
        menu.addItem(statusHeader)

        let permStatus = QuarantineService.shared.checkAppManagementPermission()
        if permStatus == .denied {
            let permItem = NSMenuItem(
                title: "⚠️ 未授予「App 管理」权限 — 点击前往授权",
                action: #selector(showPermissionGuide),
                keyEquivalent: ""
            )
            permItem.target = self
            menu.addItem(permItem)
        } else if permStatus == .granted {
            let permOk = NSMenuItem(title: "✓ 已获得「App 管理」权限", action: nil, keyEquivalent: "")
            permOk.isEnabled = false
            menu.addItem(permOk)
        }

        let toggleItem = NSMenuItem(
            title: running ? "暂停自动监听" : "恢复自动监听",
            action: #selector(toggleMonitoring),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        let scanItem = NSMenuItem(
            title: isScanning ? "正在扫描未公证应用..." : "扫描「应用程序」中未公证应用...",
            action: #selector(scanQuarantinedApps),
            keyEquivalent: "s"
        )
        scanItem.target = self
        scanItem.isEnabled = !isScanning
        menu.addItem(scanItem)

        let pickItem = NSMenuItem(
            title: "手动选择应用解除隔离...",
            action: #selector(pickAppManually),
            keyEquivalent: "o"
        )
        pickItem.target = self
        menu.addItem(pickItem)

        // History submenu
        let historyMenuItem = NSMenuItem(title: "最近处理记录", action: nil, keyEquivalent: "")
        let historySubmenu = NSMenu()
        if history.isEmpty {
            let emptyItem = NSMenuItem(title: "暂无记录", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            historySubmenu.addItem(emptyItem)
        } else {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            for rec in history {
                let item = NSMenuItem(
                    title: "\(fmt.string(from: rec.timestamp))  \(rec.appName)（\(rec.outcome.rawValue)）",
                    action: #selector(openHistoryItem(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = rec.appPath
                historySubmenu.addItem(item)
            }
        }
        historyMenuItem.submenu = historySubmenu
        menu.addItem(historyMenuItem)

        menu.addItem(.separator())

        let loginItem = NSMenuItem(
            title: "开机自动启动",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = QuarantineService.shared.isLaunchAtLoginEnabled ? .on : .off
        menu.addItem(loginItem)

        let logItem = NSMenuItem(
            title: "查看运行日志",
            action: #selector(openLogFile),
            keyEquivalent: ""
        )
        logItem.target = self
        menu.addItem(logItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 Unquarantine",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Menu Actions

    @objc private func toggleMonitoring() {
        if monitor.isRunning {
            monitor.stop()
        } else {
            monitor.start()
        }
    }

    @objc private func scanQuarantinedApps() {
        guard !isScanning else { return }
        isScanning = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let blockedApps = QuarantineService.shared.scanBlockedQuarantinedApps()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isScanning = false

                if blockedApps.isEmpty {
                    let alert = NSAlert()
                    alert.messageText = "未发现被拦截的未公证应用"
                    alert.informativeText = "已扫描 /Applications 与 ~/Applications，没有发现带有隔离属性且未通过公证的应用。"
                    alert.alertStyle = .informational
                    alert.addButton(withTitle: "好的")
                    NSApp.activate(ignoringOtherApps: true)
                    alert.runModal()
                    return
                }

                if blockedApps.count == 1, let only = blockedApps.first {
                    self.presentPrompt(for: only)
                    return
                }

                // Multiple blocked apps found: present a quick picker alert.
                let alert = NSAlert()
                alert.messageText = "发现 \(blockedApps.count) 个带有隔离属性的未公证应用"
                alert.informativeText = "请选择要处理的应用，或逐一解除隔离："
                alert.alertStyle = .informational

                let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 28), pullsDown: false)
                for app in blockedApps {
                    popup.addItem(withTitle: "\(app.appName)  —  \(app.appPath)")
                }
                alert.accessoryView = popup
                alert.addButton(withTitle: "处理所选应用")
                alert.addButton(withTitle: "取消")

                NSApp.activate(ignoringOtherApps: true)
                let resp = alert.runModal()
                if resp == .alertFirstButtonReturn {
                    let idx = popup.indexOfSelectedItem
                    if idx >= 0 && idx < blockedApps.count {
                        self.presentPrompt(for: blockedApps[idx])
                    }
                }
            }
        }
    }

    @objc private func pickAppManually() {
        let panel = NSOpenPanel()
        panel.title = "选择需要解除隔离的应用"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            presentManualPrompt(for: url.path)
        }
    }

    private func presentManualPrompt(for appPath: String) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let service = QuarantineService.shared
            let hasQ = service.hasQuarantineAttribute(at: appPath)
            let assessment = service.assessGatekeeper(at: appPath)
            let isReadOnly = service.isOnReadOnlyVolume(path: appPath)
            let appName = ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
            let bundleId = Bundle(path: appPath)?.bundleIdentifier

            DispatchQueue.main.async {
                guard let self = self else { return }
                if !hasQ {
                    let alert = NSAlert()
                    alert.messageText = "“\(appName)” 没有隔离属性"
                    alert.informativeText = "该应用不包含 com.apple.quarantine 属性，无需再次解除隔离。"
                    alert.addButton(withTitle: "打开应用")
                    alert.addButton(withTitle: "好的")
                    NSApp.activate(ignoringOtherApps: true)
                    if alert.runModal() == .alertFirstButtonReturn {
                        service.openApplication(at: appPath)
                    }
                    return
                }

                let event = BlockedAppEvent(
                    appPath: appPath,
                    appName: appName,
                    bundleIdentifier: bundleId,
                    pathHash: nil,
                    promptCode: nil,
                    detectedAt: Date(),
                    assessment: assessment,
                    isReadOnlyVolume: isReadOnly
                )
                self.presentPrompt(for: event)
            }
        }
    }

    @objc private func openHistoryItem(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    @objc private func toggleLaunchAtLogin() {
        let nextState = !QuarantineService.shared.isLaunchAtLoginEnabled
        do {
            try QuarantineService.shared.setLaunchAtLogin(enabled: nextState)
            AppLogger.shared.log("Launch at login set to \(nextState)")
        } catch {
            let alert = NSAlert()
            alert.messageText = "设置开机自启动失败"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func openLogFile() {
        let url = AppLogger.shared.logFileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            AppLogger.shared.log("Log opened by user.")
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
