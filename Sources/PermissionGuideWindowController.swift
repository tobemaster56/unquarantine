import AppKit
import Foundation

/// A draggable card displaying Unquarantine.app's icon so users can drag it
/// directly into macOS "System Settings -> Privacy & Security -> App Management".
final class DraggableAppIconView: NSView, NSDraggingSource {
    private let appURL: URL
    private let iconImage: NSImage
    private var dragStartPoint: NSPoint?
    private var isHovered = false
    private var didPushClosedHand = false
    private var trackingArea: NSTrackingArea?

    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return bounds.contains(convert(point, from: superview)) ? self : nil
    }

    init(appURL: URL = Bundle.main.bundleURL) {
        self.appURL = appURL
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 44, height: 44)
        self.iconImage = icon
        super.init(frame: .zero)
        wantsLayer = true
        setupSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupSubviews() {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView(image: iconImage)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44)
        ])

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let nameLabel = NSTextField(labelWithString: "Unquarantine.app")
        nameLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        nameLabel.textColor = .labelColor

        let hintLabel = NSTextField(labelWithString: "按住此处，直接拖入右侧「App 管理」列表中即可授权")
        hintLabel.font = .systemFont(ofSize: 11.5)
        hintLabel.textColor = .secondaryLabelColor

        textStack.addArrangedSubview(nameLabel)
        textStack.addArrangedSubview(hintLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let dragBadge = NSImageView()
        if let sym = NSImage(systemSymbolName: "hand.draw.fill", accessibilityDescription: "拖动") {
            let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            dragBadge.image = sym.withSymbolConfiguration(cfg)
            dragBadge.contentTintColor = .controlAccentColor
        }
        dragBadge.translatesAutoresizingMaskIntoConstraints = false

        row.addArrangedSubview(iconView)
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(dragBadge)

        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let insetRect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: insetRect, xRadius: 10, yRadius: 10)

        let fillColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.12)
            : NSColor.textBackgroundColor.withAlphaComponent(0.65)
        fillColor.setFill()
        path.fill()

        let strokeColor = isHovered
            ? NSColor.controlAccentColor.withAlphaComponent(0.85)
            : NSColor.separatorColor.withAlphaComponent(0.9)
        strokeColor.setStroke()
        path.lineWidth = 1.5
        let dash: [CGFloat] = [5, 4]
        path.setLineDash(dash, count: dash.count, phase: 0)
        path.stroke()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        dragStartPoint = convert(event.locationInWindow, from: nil)
        if !didPushClosedHand {
            NSCursor.closedHand.push()
            didPushClosedHand = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragStartPoint = nil
        popClosedHandIfNeeded()
    }

    override func mouseDragged(with event: NSEvent) {
        let current = convert(event.locationInWindow, from: nil)
        if let start = dragStartPoint {
            let dist = hypot(current.x - start.x, current.y - start.y)
            guard dist >= 3 else { return }
        }
        dragStartPoint = nil

        let draggingItem = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        let dragSize = NSSize(width: 56, height: 56)
        let origin = NSPoint(x: current.x - dragSize.width / 2, y: current.y - dragSize.height / 2)
        draggingItem.setDraggingFrame(NSRect(origin: origin, size: dragSize), contents: iconImage)

        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return context == .outsideApplication ? .copy : .generic
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        popClosedHandIfNeeded()
    }

    private func popClosedHandIfNeeded() {
        if didPushClosedHand {
            NSCursor.pop()
            didPushClosedHand = false
        }
    }
}

final class PermissionGuideWindowController: NSWindowController, NSWindowDelegate {
    private let onDismissed: () -> Void
    private var statusBadgeLabel: NSTextField!
    private var pollTimer: Timer?
    private var didFinish = false

    init(onDismissed: @escaping () -> Void) {
        self.onDismissed = onDismissed

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 326),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Unquarantine 权限设置"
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
        positionOnActiveScreen(window, dockLeft: false)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        startPollingPermission()
    }

    func windowWillClose(_ notification: Notification) {
        stopPolling()
        notifyDismissedIfNeeded()
    }

    private func notifyDismissedIfNeeded() {
        guard !didFinish else { return }
        didFinish = true
        onDismissed()
    }

    private func positionOnActiveScreen(_ window: NSWindow, dockLeft: Bool) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visibleFrame = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let x: CGFloat
        if dockLeft {
            // Move aside to the left so System Settings sits comfortably beside it for easy drag-and-drop.
            x = max(visibleFrame.minX + 36, visibleFrame.minX + visibleFrame.width * 0.08)
        } else {
            x = visibleFrame.midX - size.width / 2
        }
        let y = visibleFrame.midY - size.height / 2 + 30
        if dockLeft {
            window.animator().setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }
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

        // Header
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .top
        headerRow.spacing = 14

        let iconView = NSImageView()
        if let sym = NSImage(systemSymbolName: "lock.shield.fill", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 36, weight: .semibold)
            iconView.image = sym.withSymbolConfiguration(cfg)
            iconView.contentTintColor = .systemOrange
        }
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 44),
            iconView.heightAnchor.constraint(equalToConstant: 44)
        ])

        let headerText = NSStackView()
        headerText.orientation = .vertical
        headerText.alignment = .leading
        headerText.spacing = 4

        let titleLabel = NSTextField(labelWithString: "需要授予「App 管理」权限")
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = .labelColor

        let descLabel = NSTextField(wrappingLabelWithString: "macOS 会阻止应用修改 /Applications 内其他应用的属性。先打开系统设置，再把下方图标直接拖进「App 管理」列表即可完成授权。")
        descLabel.font = .systemFont(ofSize: 12.5)
        descLabel.textColor = .secondaryLabelColor

        headerText.addArrangedSubview(titleLabel)
        headerText.addArrangedSubview(descLabel)
        headerRow.addArrangedSubview(iconView)
        headerRow.addArrangedSubview(headerText)
        mainStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // Draggable App Icon Card (drag directly into System Settings -> App Management!)
        let dragCard = DraggableAppIconView()
        dragCard.translatesAutoresizingMaskIntoConstraints = false
        mainStack.addArrangedSubview(dragCard)
        dragCard.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
        dragCard.heightAnchor.constraint(equalToConstant: 66).isActive = true

        // Quick 2-step hint
        let hintLabel = NSTextField(wrappingLabelWithString: "步骤：① 点击「打开系统设置」 → ② 把上方虚线框里的 Unquarantine 图标拖入「App 管理」列表（或直接打开列表中已有的开关）。")
        hintLabel.font = .systemFont(ofSize: 11.5)
        hintLabel.textColor = .secondaryLabelColor
        mainStack.addArrangedSubview(hintLabel)
        hintLabel.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true

        // Live status indicator
        statusBadgeLabel = NSTextField(labelWithString: "● 当前状态：尚未授予「App 管理」权限（授权后自动检测）")
        statusBadgeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusBadgeLabel.textColor = .systemOrange
        mainStack.addArrangedSubview(statusBadgeLabel)

        // Footer buttons
        let buttonRow = NSStackView()
        buttonRow.orientation = .horizontal
        buttonRow.alignment = .centerY
        buttonRow.spacing = 10

        let laterButton = NSButton(title: "稍后再说", target: self, action: #selector(closeTapped))
        laterButton.bezelStyle = .rounded
        laterButton.keyEquivalent = "\u{1b}"

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let openSettingsButton = NSButton(title: "打开系统设置（App 管理）", target: self, action: #selector(openSettingsTapped))
        openSettingsButton.bezelStyle = .rounded
        openSettingsButton.keyEquivalent = "\r"
        openSettingsButton.bezelColor = .controlAccentColor

        buttonRow.addArrangedSubview(laterButton)
        buttonRow.addArrangedSubview(spacer)
        buttonRow.addArrangedSubview(openSettingsButton)

        mainStack.addArrangedSubview(buttonRow)
        buttonRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor).isActive = true
    }

    private func startPollingPermission() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            DispatchQueue.global(qos: .utility).async {
                let status = QuarantineService.shared.checkAppManagementPermission()
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if status == .granted {
                        self.stopPolling()
                        self.statusBadgeLabel.textColor = .systemGreen
                        self.statusBadgeLabel.stringValue = "✓ 已获得「App 管理」权限，可以正常解除隔离！"
                        AppLogger.shared.log("App Management permission granted.")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            self.close()
                            self.notifyDismissedIfNeeded()
                        }
                    }
                }
            }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    @objc private func openSettingsTapped() {
        QuarantineService.shared.openAppManagementSettings()
        if let w = window {
            // Slide our floating helper neatly to the left so it sits beside System Settings for effortless drag & drop.
            positionOnActiveScreen(w, dockLeft: true)
            w.orderFrontRegardless()
        }
    }

    @objc private func closeTapped() {
        close()
    }
}
