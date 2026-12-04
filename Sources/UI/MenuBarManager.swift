import AppKit
import QuartzCore

@MainActor
final class MenuBarManager: NSObject {
    private let statusItem: NSStatusItem
    private let panel: FloatingMenuPanel
    let popoverViewController: PopoverViewController

    var onPopoverWillShow: (() -> Void)?

    private var isPanelVisible: Bool = false
    private var visibilityGeneration: UInt64 = 0
    private var lastOutsideDismissAt: TimeInterval = 0
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var appSwitchObserver: NSObjectProtocol?
    private var currentIconName: String = ""

    private let fadeDuration: TimeInterval = 0.12
    private let reopenGuardInterval: TimeInterval = 0.18

    init(registry: ProviderRegistry) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.panel = FloatingMenuPanel(contentRect: NSRect(x: 0, y: 0, width: 356, height: 420))
        self.popoverViewController = PopoverViewController(registry: registry)
        super.init()

        configureStatusItem(initialIconName: registry.primaryProvider?.productIconName ?? "agy_glyph_128.png")
        configurePanel()
    }

    private func configureStatusItem(initialIconName: String) {
        guard let button = statusItem.button else { return }
        currentIconName = initialIconName
        button.image = IconStore.shared.productIcon(named: initialIconName, size: NSSize(width: 15, height: 15))
        button.imagePosition = .imageLeading
        button.title = " --%"
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    private func configurePanel() {
        // Eagerly load view once so initial panel size is exact before first click
        let contentView = popoverViewController.view
        panel.contentView = contentView
        panel.onEscape = { [weak self] in
            self?.closePopover()
        }

        popoverViewController.onPreferredSizeChanged = { [weak self] size in
            self?.resizePanel(to: size)
        }

        let initialSize = popoverViewController.recalculatePreferredSize()
        panel.setContentSize(initialSize)
    }

    func update(primarySummary: ProviderSummary?, now: Date = Date()) {
        if let button = statusItem.button, let summary = primarySummary {
            if summary.productIconName != currentIconName {
                currentIconName = summary.productIconName
                button.image = IconStore.shared.productIcon(
                    named: summary.productIconName,
                    size: NSSize(width: 15, height: 15)
                )
            }
            if summary.isRefreshing {
                button.title = " 刷新中…"
            } else {
                button.title = " \(UsageFormatter.formatPercent(summary.primaryPercent, decimals: 2))"
            }
            button.toolTip = "NeonBar · \(summary.providerName)"
        }
        popoverViewController.reloadFromRegistry(now: now)
    }

    func refreshRelativeTimestamps() {
        if isPanelVisible {
            popoverViewController.refreshRelativeTimestamps()
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        if isPanelVisible {
            closePopover()
            return
        }
        if ProcessInfo.processInfo.systemUptime - lastOutsideDismissAt < reopenGuardInterval {
            return
        }
        showPopover()
    }

    private func showPopover() {
        guard let anchorRect = statusItemAnchorRect() else { return }

        visibilityGeneration &+= 1
        let generation = visibilityGeneration

        onPopoverWillShow?()
        popoverViewController.syncControlsFromSettings()
        popoverViewController.refreshRelativeTimestamps()
        let size = popoverViewController.recalculatePreferredSize()

        let visibleFrame = currentScreenVisibleFrame(for: anchorRect)
        let targetFrame = FloatingPanelPositioner.panelFrame(
            anchorRect: anchorRect,
            panelSize: size,
            visibleFrame: visibleFrame
        )
        panel.setFrame(targetFrame, display: true)
        panel.invalidateShadow()

        isPanelVisible = true
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        panel.makeKey()

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = fadeDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.visibilityGeneration == generation, self.isPanelVisible else { return }
                self.panel.alphaValue = 1
            }
        })

        startDismissMonitors()
    }

    func closePopover(fromOutsideEvent: Bool = false) {
        guard isPanelVisible else {
            stopDismissMonitors()
            return
        }

        isPanelVisible = false
        if fromOutsideEvent {
            lastOutsideDismissAt = ProcessInfo.processInfo.systemUptime
        }
        stopDismissMonitors()

        visibilityGeneration &+= 1
        let generation = visibilityGeneration

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = fadeDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.visibilityGeneration == generation, !self.isPanelVisible else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
            }
        })
    }

    private func resizePanel(to size: NSSize) {
        let visibleFrame = currentScreenVisibleFrame(for: statusItemAnchorRect())
        let targetFrame = FloatingPanelPositioner.resizedFrame(
            anchoringTopOf: panel.frame,
            toSize: size,
            within: visibleFrame
        )
        if abs(panel.frame.origin.x - targetFrame.origin.x) > 0.5
            || abs(panel.frame.origin.y - targetFrame.origin.y) > 0.5
            || abs(panel.frame.size.width - targetFrame.size.width) > 0.5
            || abs(panel.frame.size.height - targetFrame.size.height) > 0.5 {
            panel.setFrame(targetFrame, display: true)
            panel.invalidateShadow()
        }
    }

    private func statusItemAnchorRect() -> NSRect? {
        guard let button = statusItem.button, let buttonWindow = button.window else { return nil }
        let rectInWindow = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(rectInWindow)
        return screenRect.width > 0 ? screenRect : buttonWindow.frame
    }

    private func currentScreenVisibleFrame(for anchorRect: NSRect?) -> NSRect {
        if let buttonScreen = statusItem.button?.window?.screen {
            return buttonScreen.visibleFrame
        }
        if let anchorRect {
            let anchorCenter = NSPoint(x: anchorRect.midX, y: anchorRect.midY)
            if let matching = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) }) {
                return matching.visibleFrame
            }
        }
        if let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first {
            return screen.visibleFrame
        }
        return NSRect(x: 0, y: 0, width: 1440, height: 875)
    }

    private func shouldKeepPanelOpen(forLocalEvent event: NSEvent) -> Bool {
        if let win = event.window {
            if win === panel || win === statusItem.button?.window || win.parent === panel {
                return true
            }
            if win.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                return true
            }
            if NSStringFromClass(type(of: win)).contains("Menu") {
                return true
            }
        }
        let mouseLocation = NSEvent.mouseLocation
        if panel.frame.contains(mouseLocation) {
            return true
        }
        if let anchorRect = statusItemAnchorRect(), anchorRect.contains(mouseLocation) {
            return true
        }
        return false
    }

    private func startDismissMonitors() {
        stopDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPanelVisible else { return }
                let mouseLocation = NSEvent.mouseLocation
                if self.panel.frame.contains(mouseLocation) {
                    return
                }
                if let anchorRect = self.statusItemAnchorRect(), anchorRect.contains(mouseLocation) {
                    return
                }
                self.closePopover(fromOutsideEvent: true)
            }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isPanelVisible else { return event }
            if !self.shouldKeepPanelOpen(forLocalEvent: event) {
                self.closePopover(fromOutsideEvent: true)
            }
            return event
        }

        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isPanelVisible else { return }
                if let activatedPID, activatedPID != ProcessInfo.processInfo.processIdentifier {
                    self.closePopover(fromOutsideEvent: true)
                }
            }
        }
    }

    private func stopDismissMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localClickMonitor {
            NSEvent.removeMonitor(monitor)
            localClickMonitor = nil
        }
        if let observer = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appSwitchObserver = nil
        }
    }
}
