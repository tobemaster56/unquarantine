import AppKit
import Foundation

final class PromptWindowController: NSWindowController, NSWindowDelegate {
    private let event: BlockedAppEvent
    private let isSystemPromptActive: () -> Bool
    private let scheduleDeferredOpen: (@escaping () -> Void) -> Void
    private let cancelDeferredOpen: () -> Void
    private let onFinished: (UnquarantineOutcome) -> Void

    private var statusLabel: NSTextField!
    private var spinner: NSProgressIndicator!
    private var primaryButton: NSButton!
    private var secondaryButton: NSButton!
    private var cancelButton: NSButton!
    private var openPermButton: NSButton!
    private var adminRetryButton: NSButton!
    private var copyButton: NSButton!

    private var isExecuting = false
    private var didComplete = false
    private var didNotifyFinished = false
    private var pendingOutcome: UnquarantineOutcome?
    private var lastOpenAfterRemove = true

    init(
        event: BlockedAppEvent,
        isSystemPromptActive: @escaping () -> Bool = { false },
        scheduleDeferredOpen: @escaping (@escaping () -> Void) -> Void = { $0() },
        cancelDeferredOpen: @escaping () -> Void = {},
        onFinished: @escaping (UnquarantineOutcome) -> Void
    ) {
        self.event = event
        self.isSystemPromptActive = isSystemPromptActive
        self.scheduleDeferredOpen = scheduleDeferredOpen
        self.cancelDeferredOpen = cancelDeferredOpen
        self.onFinished = onFinished

        let panelWidth: CGFloat = 520
        let panelHeight: CGFloat = (event.isReadOnlyVolume || event.assessment.isMalwareWarning) ? 310 : 258
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Unquarantine"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true

        super.init(window: panel)
        panel.delegate = self
        setupUI(in: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showFloating() {
        guard let window = window else { return }
        positionOnActiveScreen(window)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        AppLogger.shared.log("Popup shown: visible=\(window.isVisible), level=\(window.level.rawValue), frame=\(window.frame)")
    }

    private func positionOnActiveScreen(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let x = visibleFrame.midX - size.width / 2
        // Place slightly above vertical center so it stands out clearly alongside Gatekeeper's alert.
        let y = visibleFrame.midY - size.height / 2 + 40
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func windowWillClose(_ notification: Notification) {
        if pendingOutcome == nil {
            cancelDeferredOpen()
        }
        notifyFinishedIfNeeded(pendingOutcome ?? .ignored)
    }

    private func notifyFinishedIfNeeded(_ outcome: UnquarantineOutcome) {
        guard !didNotifyFinished else { return }
        didNotifyFinished = true
        didComplete = true
        onFinished(outcome)
    }

    private func setupUI(in window: NSWindow) {
        let root = NSVisualEffectView(frame: window.contentRect(forFrameRect: window.frame))
        root.material = .hudWindow
        root.state = .active
        root.blendingMode = .behindWindow
        window.contentView = root

        let mainStack = NSStackView()
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 14
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            mainStack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -18)
        ])

        // 1. Header: App icon + Title + App name & path
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .top
        headerRow.spacing = 14
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView()
        let appIcon = NSWorkspace.shared.icon(forFile: event.appPath)
        appIcon.size = NSSize(width: 56, height: 56)
        iconView.image = appIcon
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 56),
            iconView.heightAnchor.constraint(equalToConstant: 56)
        ])

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 4

        let titleField = NSTextField(labelWithString: headerTitleText())
        titleField.font = .systemFont(ofSize: 15, weight: .semibold)
        titleField.textColor = .labelColor

        let subtitleField = NSTextField(wrappingLabelWithString: "“\(event.appName)” 带有 macOS 隔离属性（com.apple.quarantine），是否执行命令解除隔离？")
        subtitleField.font = .systemFont(ofSize: 12.5)
        subtitleField.textColor = .secondaryLabelColor
        subtitleField.maximumNumberOfLines = 2

        let pathRow = NSStackView()
        pathRow.orientation = .horizontal
        pathRow.alignment = .centerY
        pathRow.spacing = 8

        let pathField = NSTextField(labelWithString: event.appPath)
        pathField.font = .systemFont(ofSize: 11)
        pathField.textColor = .tertiaryLabelColor
        pathField.lineBreakMode = .byTruncatingMiddle
        pathField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let revealButton = NSButton(title: "在访达中显示", target: self, action: #selector(revealInFinder))
        revealButton.bezelStyle = .inline
        revealButton.font = .systemFont(ofSize: 11)
        revealButton.setContentHuggingPriority(.required, for: .horizontal)

        pathRow.addArrangedSubview(pathField)
        pathRow.addArrangedSubview(revealButton)

        textStack.addArrangedSubview(titleField)
        textStack.addArrangedSubview(subtitleField)
        textStack.addArrangedSubview(pathRow)

        headerRow.addArrangedSubview(iconView)
        headerRow.addArrangedSubview(textStack)
        mainStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 2. Optional Warning Banner (Read-only DMG or Malware warning)
        if event.isReadOnlyVolume {
            let banner = makeBanner(
                text: "该应用当前位于只读磁盘映像中，无法直接修改属性。请先将其拖入「应用程序」文件夹后再解除隔离。",
                color: .systemOrange
            )
            mainStack.addArrangedSubview(banner)
            banner.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        } else if event.assessment.isMalwareWarning {
            let banner = makeBanner(
                text: "安全警告：系统检测提示该应用可能存在恶意软件风险或证书已被吊销（\(event.assessment.detailText)），请谨慎确认来源！",
                color: .systemRed
            )
            mainStack.addArrangedSubview(banner)
            banner.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        }

        // 3. Command Preview Box
        let cmdContainer = NSView()
        cmdContainer.wantsLayer = true
        cmdContainer.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.65).cgColor
        cmdContainer.layer?.cornerRadius = 8
        cmdContainer.layer?.borderWidth = 1
        cmdContainer.layer?.borderColor = NSColor.separatorColor.cgColor
        cmdContainer.translatesAutoresizingMaskIntoConstraints = false

        let cmdLabel = NSTextField(wrappingLabelWithString: event.commandPreview)
        cmdLabel.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        cmdLabel.textColor = .labelColor
        cmdLabel.isSelectable = true
        cmdLabel.translatesAutoresizingMaskIntoConstraints = false

        copyButton = NSButton(title: "复制", target: self, action: #selector(copyCommand))
        copyButton.bezelStyle = .rounded
        copyButton.controlSize = .small
        copyButton.font = .systemFont(ofSize: 11)
        copyButton.translatesAutoresizingMaskIntoConstraints = false

        cmdContainer.addSubview(cmdLabel)
        cmdContainer.addSubview(copyButton)

        NSLayoutConstraint.activate([
            cmdLabel.topAnchor.constraint(equalTo: cmdContainer.topAnchor, constant: 10),
            cmdLabel.bottomAnchor.constraint(equalTo: cmdContainer.bottomAnchor, constant: -10),
            cmdLabel.leadingAnchor.constraint(equalTo: cmdContainer.leadingAnchor, constant: 12),
            cmdLabel.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -10),

            copyButton.centerYAnchor.constraint(equalTo: cmdContainer.centerYAnchor),
            copyButton.trailingAnchor.constraint(equalTo: cmdContainer.trailingAnchor, constant: -10),
            copyButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])

        mainStack.addArrangedSubview(cmdContainer)
        cmdContainer.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // 4. Progress & Status Row
        let statusStack = NSStackView()
        statusStack.orientation = .vertical
        statusStack.alignment = .leading
        statusStack.spacing = 6

        let statusRow = NSStackView()
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8

        spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        statusLabel = NSTextField(wrappingLabelWithString: "")
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isHidden = true

        statusRow.addArrangedSubview(spinner)
        statusRow.addArrangedSubview(statusLabel)

        let recoveryRow = NSStackView()
        recoveryRow.orientation = .horizontal
        recoveryRow.alignment = .centerY
        recoveryRow.spacing = 8

        openPermButton = NSButton(title: "前往授予「App 管理」权限", target: self, action: #selector(openPermissionSettings))
        openPermButton.bezelStyle = .rounded
        openPermButton.controlSize = .small
        openPermButton.isHidden = true

        adminRetryButton = NSButton(title: "使用管理员权限重试", target: self, action: #selector(retryWithAdmin))
        adminRetryButton.bezelStyle = .rounded
        adminRetryButton.controlSize = .small
        adminRetryButton.isHidden = true

        recoveryRow.addArrangedSubview(openPermButton)
        recoveryRow.addArrangedSubview(adminRetryButton)

        statusStack.addArrangedSubview(statusRow)
        statusStack.addArrangedSubview(recoveryRow)
        mainStack.addArrangedSubview(statusStack)
        statusStack.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        statusRow.widthAnchor.constraint(equalTo: statusStack.widthAnchor).isActive = true

        // 5. Action Buttons Row
        let buttonRow = NSStackView()
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 10
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        cancelButton = NSButton(title: "忽略", target: self, action: #selector(cancelTapped))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}" // Escape

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        secondaryButton = NSButton(title: "仅解除隔离", target: self, action: #selector(removeOnlyTapped))
        secondaryButton.bezelStyle = .rounded

        primaryButton = NSButton(title: "解除隔离并打开", target: self, action: #selector(removeAndOpenTapped))
        primaryButton.bezelStyle = .rounded
        if !event.isReadOnlyVolume && !event.assessment.isMalwareWarning {
            primaryButton.keyEquivalent = "\r" // Return
            primaryButton.bezelColor = .controlAccentColor
        }

        if event.isReadOnlyVolume {
            primaryButton.isEnabled = false
            secondaryButton.isEnabled = false
        }

        buttonRow.addArrangedSubview(cancelButton)
        buttonRow.addArrangedSubview(spacer)
        buttonRow.addArrangedSubview(secondaryButton)
        buttonRow.addArrangedSubview(primaryButton)

        mainStack.addArrangedSubview(buttonRow)
        buttonRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func headerTitleText() -> String {
        if event.assessment.isMalwareWarning {
            return "检测到系统安全拦截（高风险警告）"
        }
        if event.isReadOnlyVolume {
            return "检测到未公证应用（位于只读镜像）"
        }
        return "检测到未公证应用被系统拦截"
    }

    private func makeBanner(text: String, color: NSColor) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = color.withAlphaComponent(0.14).cgColor
        box.layer?.cornerRadius = 8
        box.layer?.borderWidth = 1
        box.layer?.borderColor = color.withAlphaComponent(0.45).cgColor
        box.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = color
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10)
        ])
        return box
    }

    // MARK: - Actions

    @objc private func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: event.appPath)])
    }

    @objc private func copyCommand() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(event.commandPreview, forType: .string)
        copyButton.title = "已复制"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copyButton.title = "复制"
        }
    }

    @objc private func cancelTapped() {
        guard !isExecuting else { return }
        pendingOutcome = .ignored
        close()
    }

    @objc private func removeOnlyTapped() {
        runRemoval(openAfter: false, useAdmin: false)
    }

    @objc private func removeAndOpenTapped() {
        runRemoval(openAfter: true, useAdmin: false)
    }

    @objc private func retryWithAdmin() {
        runRemoval(openAfter: lastOpenAfterRemove, useAdmin: true)
    }

    @objc private func openPermissionSettings() {
        QuarantineService.shared.openAppManagementSettings()
    }

    private func runRemoval(openAfter: Bool, useAdmin: Bool) {
        guard !isExecuting else { return }
        isExecuting = true
        lastOpenAfterRemove = openAfter
        setControlsEnabled(false)
        openPermButton.isHidden = true
        adminRetryButton.isHidden = true
        statusLabel.isHidden = false
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = useAdmin ? "正在请求管理员权限并移除隔离属性..." : "正在执行 xattr 移除隔离属性..."
        spinner.startAnimation(nil)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let result: Result<Void, QuarantineError>
            if useAdmin {
                result = QuarantineService.shared.removeQuarantineWithAdminPrivileges(at: self.event.appPath)
            } else {
                result = QuarantineService.shared.removeQuarantine(at: self.event.appPath)
            }

            DispatchQueue.main.async {
                self.spinner.stopAnimation(nil)
                self.isExecuting = false

                switch result {
                case .success:
                    AppLogger.shared.log("Removed quarantine for \(self.event.appPath) (openAfter=\(openAfter), admin=\(useAdmin))")
                    let outcome: UnquarantineOutcome = openAfter ? .removedAndOpened : .removedOnly
                    self.pendingOutcome = outcome
                    self.didComplete = true

                    if openAfter && self.isSystemPromptActive() {
                        // System Gatekeeper alert is still holding syspolicyd's evaluation lock for this app.
                        // Slide our window up out of the way so the user can click "完成", then auto-launch!
                        self.statusLabel.textColor = .systemGreen
                        self.statusLabel.stringValue = "✓ 已解除隔离！请点击系统提示框的「完成」，随后将自动打开应用..."
                        self.moveAsideForSystemAlert()
                        self.scheduleDeferredOpen { [weak self] in
                            guard let self = self else { return }
                            self.statusLabel.stringValue = "✓ 正在打开 \(self.event.appName)..."
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                self.close()
                                self.notifyFinishedIfNeeded(outcome)
                            }
                        }
                    } else {
                        self.statusLabel.textColor = .systemGreen
                        self.statusLabel.stringValue = openAfter ? "已解除隔离，正在打开应用..." : "已成功解除隔离属性！"
                        if openAfter {
                            QuarantineService.shared.openApplication(at: self.event.appPath, forceNewInstance: true) { error in
                                if let error = error {
                                    AppLogger.shared.log("Failed to launch \(self.event.appPath): \(error.localizedDescription)", level: "ERROR")
                                }
                            }
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
                            self.close()
                            self.notifyFinishedIfNeeded(outcome)
                        }
                    }

                case .failure(let err):
                    self.setControlsEnabled(true)
                    self.statusLabel.textColor = .systemRed
                    self.statusLabel.stringValue = err.localizedDescription
                    AppLogger.shared.log("Failed to remove quarantine for \(self.event.appPath): \(err.localizedDescription)", level: "ERROR")
                    if case .permissionDenied = err {
                        self.openPermButton.isHidden = false
                        self.adminRetryButton.isHidden = false
                        if let w = self.window, w.frame.height < 300 {
                            var f = w.frame
                            let delta: CGFloat = 310 - f.height
                            f.size.height = 310
                            f.origin.y -= delta
                            w.setFrame(f, display: true, animate: true)
                        }
                    }
                }
            }
        }
    }

    private func moveAsideForSystemAlert() {
        guard let window = window else { return }
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else { return }
        let size = window.frame.size
        let x = visibleFrame.midX - size.width / 2
        let y = visibleFrame.maxY - size.height - 24
        window.animator().setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func setControlsEnabled(_ enabled: Bool) {
        primaryButton.isEnabled = enabled && !event.isReadOnlyVolume
        secondaryButton.isEnabled = enabled && !event.isReadOnlyVolume
        cancelButton.isEnabled = enabled
    }
}
