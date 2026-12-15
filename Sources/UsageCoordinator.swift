import AppKit
import Foundation

@MainActor
final class UsageCoordinator {
    nonisolated static let startupRefreshDelay: TimeInterval = 90

    private let registry: ProviderRegistry
    private let menuBar: MenuBarManager?
    private let touchBar: TouchBarManager?
    private let settings: SettingsStore
    private let startupDelay: TimeInterval

    private var startupRefreshWorkItem: DispatchWorkItem?
    private var startupRefreshGeneration: UInt64 = 0
    private var refreshTimer: Timer?
    private var uiTickTimer: Timer?
    private var lastAttemptAt: Date?
    private var isSleepingOrLocked: Bool = false

    var hasPendingStartupRefresh: Bool {
        startupRefreshWorkItem != nil
    }

    init(
        registry: ProviderRegistry,
        menuBar: MenuBarManager?,
        touchBar: TouchBarManager?,
        startupRefreshDelay: TimeInterval = UsageCoordinator.startupRefreshDelay,
        settings: SettingsStore = .shared
    ) {
        self.registry = registry
        self.menuBar = menuBar
        self.touchBar = touchBar
        self.startupDelay = max(0, startupRefreshDelay)
        self.settings = settings
        bindCallbacks()
        registerWorkspaceObservers()
    }

    func start() {
        registry.startAll()
        scheduleRefreshTimer()
        startUITickTimer()
        pushStateToUI()
        scheduleStartupRefresh()
    }

    func stop() {
        cancelPendingStartupRefresh(reason: "stop")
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

        menuBar?.onPopoverWillShow = { [weak self] in
            self?.registry.refreshCachedStatuses()
        }

        menuBar?.popoverViewController.onRequestRefresh = { [weak self] in
            self?.triggerSelectedRefresh(reason: "popover-manual")
        }

        menuBar?.popoverViewController.onChangeInterval = { [weak self] interval in
            guard let self else { return }
            self.settings.refreshInterval = interval
            self.scheduleRefreshTimer()
            self.pushStateToUI()
        }

        menuBar?.popoverViewController.onToggleLaunchAtLogin = { enabled in
            LaunchAgentManager.setEnabled(enabled)
        }

        menuBar?.popoverViewController.onRequestQuit = {
            AppLogger.shared.info("User clicked Quit from popover")
            NSApp.terminate(nil)
        }

        touchBar?.onRequestRefresh = { [weak self] in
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
        cancelPendingStartupRefresh(reason: notification.name.rawValue)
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
              let interval = settings.refreshInterval.timeInterval else {
            return
        }
        let elapsed = lastAttemptAt.map { Date().timeIntervalSince($0) } ?? interval
        if elapsed >= interval {
            triggerRefreshAll(reason: "post-wake-overdue")
        }
    }

    private func scheduleStartupRefresh() {
        cancelPendingStartupRefresh(reason: nil)
        startupRefreshGeneration &+= 1
        let generation = startupRefreshGeneration
        let delay = startupDelay

        AppLogger.shared.info("Scheduled initial startup refresh in \(Int(delay.rounded()))s")
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.startupRefreshGeneration == generation,
                      self.startupRefreshWorkItem != nil else {
                    return
                }
                self.startupRefreshWorkItem = nil
                guard !self.isSleepingOrLocked else {
                    AppLogger.shared.info("Skipped delayed startup refresh because system/screen is sleeping")
                    return
                }
                self.triggerRefreshAll(reason: "startup")
            }
        }
        startupRefreshWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelPendingStartupRefresh(reason: String?) {
        guard let item = startupRefreshWorkItem else { return }
        startupRefreshGeneration &+= 1
        item.cancel()
        startupRefreshWorkItem = nil
        if let reason {
            AppLogger.shared.info("Cancelled pending startup refresh (reason=\(reason))")
        }
    }

    private func scheduleRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard !isSleepingOrLocked,
              let interval = settings.refreshInterval.timeInterval else {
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
                self.menuBar?.refreshRelativeTimestamps()
                self.touchBar?.update(summary: self.registry.primarySummary(now: now))
            }
        }
    }

    func triggerRefreshAll(reason: String) {
        cancelPendingStartupRefresh(reason: reason)
        lastAttemptAt = Date()
        registry.refreshAll(reason: reason)
    }

    func triggerSelectedRefresh(reason: String) {
        cancelPendingStartupRefresh(reason: reason)
        lastAttemptAt = Date()
        if let selected = registry.selectedProvider {
            selected.refresh(reason: reason)
        } else {
            registry.refreshAll(reason: reason)
        }
    }

    func triggerPrimaryRefresh(reason: String) {
        cancelPendingStartupRefresh(reason: reason)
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
        menuBar?.update(primarySummary: summary, now: now)
        touchBar?.update(summary: summary)
    }
}
