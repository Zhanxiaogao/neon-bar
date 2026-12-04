import AppKit
import Foundation

@MainActor
final class UsageCoordinator {
    private let registry: ProviderRegistry
    private let menuBar: MenuBarManager
    private let touchBar: TouchBarManager

    private var refreshTimer: Timer?
    private var uiTickTimer: Timer?
    private var lastAttemptAt: Date?
    private var isSleepingOrLocked: Bool = false

    init(registry: ProviderRegistry, menuBar: MenuBarManager, touchBar: TouchBarManager) {
        self.registry = registry
        self.menuBar = menuBar
        self.touchBar = touchBar
        bindCallbacks()
        registerWorkspaceObservers()
    }

    func start() {
        registry.startAll()
        scheduleRefreshTimer()
        startUITickTimer()
        pushStateToUI()
        triggerRefreshAll(reason: "startup")
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        uiTickTimer?.invalidate()
        uiTickTimer = nil
        registry.stopAll()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func bindCallbacks() {
        registry.onOrderChanged = { [weak self] in
            guard let self else { return }
            let primaryID = self.registry.primaryProvider?.id ?? "none"
            AppLogger.shared.info("Provider order updated: \(self.registry.providerOrder.joined(separator: ", ")) (primary=\(primaryID))")
            self.pushStateToUI()
        }

        registry.onSelectionChanged = { [weak self] selectedID in
            AppLogger.shared.info("Selected provider switched to: \(selectedID)")
            self?.pushStateToUI()
        }

        registry.onProviderStateChanged = { [weak self] _ in
            self?.pushStateToUI()
        }

        menuBar.onPopoverWillShow = { [weak self] in
            self?.registry.refreshCachedStatuses()
        }

        menuBar.popoverViewController.onRequestRefresh = { [weak self] in
            self?.triggerSelectedRefresh(reason: "popover-manual")
        }

        menuBar.popoverViewController.onChangeInterval = { [weak self] interval in
            SettingsStore.shared.refreshInterval = interval
            self?.scheduleRefreshTimer()
            self?.pushStateToUI()
        }

        menuBar.popoverViewController.onToggleLaunchAtLogin = { enabled in
            LaunchAgentManager.setEnabled(enabled)
        }

        menuBar.popoverViewController.onRequestQuit = {
            AppLogger.shared.info("User clicked Quit from popover")
            NSApp.terminate(nil)
        }

        touchBar.onRequestRefresh = { [weak self] in
            self?.triggerPrimaryRefresh(reason: "touchbar-manual")
        }
    }

    private func registerWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            self,
            selector: #selector(handlePauseNotification(_:)),
            name: NSWorkspace.screensDidSleepNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handlePauseNotification(_:)),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleWakeNotification(_:)),
            name: NSWorkspace.screensDidWakeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleWakeNotification(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handlePauseNotification(_ notification: Notification) {
        guard !isSleepingOrLocked else { return }
        isSleepingOrLocked = true
        refreshTimer?.invalidate()
        refreshTimer = nil
        AppLogger.shared.info("Paused auto-refresh due to \(notification.name.rawValue)")
    }

    @objc private func handleWakeNotification(_ notification: Notification) {
        let wasPaused = isSleepingOrLocked
        isSleepingOrLocked = false
        AppLogger.shared.info("System/screen woke (\(notification.name.rawValue)); resuming schedule")
        scheduleRefreshTimer()
        pushStateToUI()

        guard wasPaused,
              let interval = SettingsStore.shared.refreshInterval.timeInterval else {
            return
        }
        let elapsed = lastAttemptAt.map { Date().timeIntervalSince($0) } ?? interval
        if elapsed >= interval {
            triggerRefreshAll(reason: "post-wake-overdue")
        }
    }

    private func scheduleRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard !isSleepingOrLocked,
              let interval = SettingsStore.shared.refreshInterval.timeInterval else {
            return
        }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.triggerRefreshAll(reason: "scheduled-timer")
            }
        }
    }

    private func startUITickTimer() {
        uiTickTimer?.invalidate()
        uiTickTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isSleepingOrLocked else { return }
                let now = Date()
                self.menuBar.refreshRelativeTimestamps()
                self.touchBar.update(summary: self.registry.primarySummary(now: now))
            }
        }
    }

    func triggerRefreshAll(reason: String) {
        lastAttemptAt = Date()
        registry.refreshAll(reason: reason)
    }

    func triggerSelectedRefresh(reason: String) {
        lastAttemptAt = Date()
        if let selected = registry.selectedProvider {
            selected.refresh(reason: reason)
        } else {
            registry.refreshAll(reason: reason)
        }
    }

    func triggerPrimaryRefresh(reason: String) {
        lastAttemptAt = Date()
        if let primary = registry.primaryProvider {
            primary.refresh(reason: reason)
        } else {
            registry.refreshAll(reason: reason)
        }
    }

    private func pushStateToUI() {
        let now = Date()
        let summary = registry.primarySummary(now: now)
        menuBar.update(primarySummary: summary, now: now)
        touchBar.update(summary: summary)
    }
}
