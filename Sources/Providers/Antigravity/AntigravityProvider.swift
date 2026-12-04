import AppKit
import Foundation

@MainActor
final class AntigravityProvider: UsageProvider {
    typealias FetchVersionHandler = (Bool, @escaping @Sendable (String) -> Void) -> Void
    typealias FetchRemoteLatestVersionHandler = (@escaping @Sendable (Result<String, Error>) -> Void) -> Void
    typealias FetchUsageHandler = (@escaping @Sendable (Result<UsageSnapshot, Error>) -> Void) -> Void
    typealias RunCLIUpdateHandler = (String, @escaping @Sendable (CLIUpdateState, String) -> Void) -> Void
    typealias LogInfoHandler = (String) -> Void

    let id: String = "antigravity"
    let displayName: String = "Antigravity"
    let productIconName: String = "agy_glyph_128.png"
    let subtitle: String = "Antigravity CLI"
    let supportsCLIUpdate: Bool = true

    private(set) var currentSnapshot: UsageSnapshot?
    private(set) var cliVersion: String = "CLI"
    private(set) var latestRemoteVersion: String?
    private(set) var updateState: CLIUpdateState = .unknown
    private(set) var updateNoticeText: String?
    private(set) var updateNoticeIsError: Bool = false
    private(set) var lastErrorMessage: String?
    private(set) var isRefreshing: Bool = false
    private(set) var isCheckingUpdate: Bool = false
    private(set) var isUpdatingCLI: Bool = false

    private var activeCheckIsUserInitiated: Bool = false
    private var noticeDismissWorkItem: DispatchWorkItem?
    private let fetchVersionHandler: FetchVersionHandler
    private let fetchRemoteLatestVersionHandler: FetchRemoteLatestVersionHandler
    private let fetchUsageHandler: FetchUsageHandler
    private let runCLIUpdateHandler: RunCLIUpdateHandler
    private let logInfo: LogInfoHandler

    init(
        fetchVersion: @escaping FetchVersionHandler = { forceRefresh, completion in
            AgyRunner.shared.fetchVersion(forceRefresh: forceRefresh, completion: completion)
        },
        fetchRemoteLatestVersion: @escaping FetchRemoteLatestVersionHandler = { completion in
            AgyRunner.shared.fetchRemoteLatestVersion(completion: completion)
        },
        fetchUsage: @escaping FetchUsageHandler = { completion in
            AgyRunner.shared.fetchUsage(completion: completion)
        },
        runCLIUpdate: @escaping RunCLIUpdateHandler = { previousVersion, completion in
            AgyRunner.shared.runCLIUpdate(previousVersion: previousVersion, completion: completion)
        },
        logInfo: @escaping LogInfoHandler = { message in
            AppLogger.shared.info(message)
        }
    ) {
        self.fetchVersionHandler = fetchVersion
        self.fetchRemoteLatestVersionHandler = fetchRemoteLatestVersion
        self.fetchUsageHandler = fetchUsage
        self.runCLIUpdateHandler = runCLIUpdate
        self.logInfo = logInfo
    }

    var lastUpdatedAt: Date? {
        currentSnapshot?.fetchedAt
    }

    var onStateChanged: (() -> Void)?

    func start() {
        syncCLIVersion(forceRefresh: false, triggerRemoteCheck: false)
    }

    func stop() {
        noticeDismissWorkItem?.cancel()
        noticeDismissWorkItem = nil
    }

    func refreshCachedStatus() {
        // Intentionally does NOT read stale local `update_status.json`.
        // Remote version checks are driven by startup/scheduled/manual refresh and explicit user check clicks.
    }

    private func syncCLIVersion(
        forceRefresh: Bool,
        triggerRemoteCheck: Bool,
        remoteCheckUserInitiated: Bool = false
    ) {
        fetchVersionHandler(forceRefresh) { [weak self] version in
            Self.runOnMainActor { [weak self] in
                self?.applyFetchedVersion(
                    version,
                    triggerRemoteCheck: triggerRemoteCheck,
                    remoteCheckUserInitiated: remoteCheckUserInitiated
                )
            }
        }
    }

    private func applyFetchedVersion(
        _ rawVersion: String,
        triggerRemoteCheck: Bool,
        remoteCheckUserInitiated: Bool
    ) {
        guard !isUpdatingCLI else { return }

        let version = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let isValidVersion = !version.isEmpty && version != "CLI"
        var changed = false

        if isValidVersion {
            let previousVersion = cliVersion
            let versionChanged = version != previousVersion
            if versionChanged {
                cliVersion = version
                changed = true
                if previousVersion == "CLI" {
                    logInfo("Detected agy version: \(version)")
                } else {
                    logInfo("Detected agy version changed: \(previousVersion) -> \(version)")
                }
            }

            if let latestRemoteVersion, !isCheckingUpdate {
                let reevaluated = CLIUpdateParser.evaluateRemoteVersion(
                    currentVersion: cliVersion,
                    remoteVersion: latestRemoteVersion
                )
                if reevaluated != updateState {
                    if case .updated = updateState, case .upToDate = reevaluated, !versionChanged {
                        // Preserve recent "已更新" confirmation until a fresh check or version change occurs.
                    } else {
                        updateState = reevaluated
                        changed = true
                    }
                }
            }
        }

        if changed {
            onStateChanged?()
        }

        if triggerRemoteCheck {
            startRemoteVersionRequest(userInitiated: remoteCheckUserInitiated)
        }
    }

    /// Read-only remote version check. NEVER executes `agy update`.
    func checkForUpdates(userInitiated: Bool = true) {
        guard !isUpdatingCLI else { return }
        if userInitiated, !updateState.canTriggerCheck, !isCheckingUpdate {
            return
        }

        if isCheckingUpdate {
            if userInitiated && !activeCheckIsUserInitiated {
                activeCheckIsUserInitiated = true
                noticeDismissWorkItem?.cancel()
                updateState = .checking
                updateNoticeText = nil
                updateNoticeIsError = false
                onStateChanged?()
            }
            return
        }

        if userInitiated {
            isCheckingUpdate = true
            activeCheckIsUserInitiated = true
            noticeDismissWorkItem?.cancel()
            updateState = .checking
            updateNoticeText = nil
            updateNoticeIsError = false
            onStateChanged?()

            // Refresh local version first so SemVer comparison always reflects the live binary on disk.
            syncCLIVersion(forceRefresh: true, triggerRemoteCheck: true, remoteCheckUserInitiated: true)
            return
        }

        startRemoteVersionRequest(userInitiated: false)
    }

    private func startRemoteVersionRequest(userInitiated: Bool) {
        guard !isUpdatingCLI else { return }

        if !userInitiated {
            guard !isCheckingUpdate else { return }
            isCheckingUpdate = true
            activeCheckIsUserInitiated = false
            if updateState == .unknown {
                updateState = .checking
                onStateChanged?()
            }
        }

        fetchRemoteLatestVersionHandler { [weak self] result in
            Self.runOnMainActor { [weak self] in
                self?.handleRemoteVersionResult(result)
            }
        }
    }

    private func handleRemoteVersionResult(_ result: Result<String, Error>) {
        guard !isUpdatingCLI else { return }

        let wasUserInitiated = activeCheckIsUserInitiated
        isCheckingUpdate = false
        activeCheckIsUserInitiated = false

        switch result {
        case .success(let rawRemote):
            let remoteVersion = CLIUpdateParser.normalizeVersion(rawRemote)
            guard CLIUpdateParser.hasValidSemver(remoteVersion) else {
                let errMsg = CLIUpdateCheckError.invalidVersion(rawRemote).localizedDescription
                applyCheckFailure(detail: errMsg, wasUserInitiated: wasUserInitiated)
                return
            }

            latestRemoteVersion = remoteVersion
            let evaluated = CLIUpdateParser.evaluateRemoteVersion(
                currentVersion: cliVersion,
                remoteVersion: remoteVersion
            )
            logInfo(
                "Remote agy version check: local=\(cliVersion), remote=\(remoteVersion), result=\(evaluated.badgeTitle)"
            )

            switch evaluated {
            case .updateAvailable(let latest, _):
                updateState = evaluated
                if wasUserInitiated {
                    let target = latest ?? remoteVersion
                    updateNoticeText = "发现新版本 \(target)，点击「立即更新」开始升级"
                    updateNoticeIsError = false
                    scheduleClearUpdateNotice(after: 7.0)
                } else if updateNoticeIsError {
                    updateNoticeText = nil
                    updateNoticeIsError = false
                }
            case .upToDate(let current):
                updateState = evaluated
                if wasUserInitiated {
                    updateNoticeText = "当前已是最新版本（\(current)）"
                    updateNoticeIsError = false
                    scheduleClearUpdateNotice(after: 4.5)
                } else if updateNoticeIsError {
                    updateNoticeText = nil
                    updateNoticeIsError = false
                }
            case .unknown:
                if wasUserInitiated {
                    applyCheckFailure(detail: "未能获取本机 agy 版本", wasUserInitiated: true)
                    return
                }
                if updateState == .checking {
                    updateState = .unknown
                }
            default:
                updateState = evaluated
            }
            onStateChanged?()

        case .failure(let error):
            applyCheckFailure(detail: error.localizedDescription, wasUserInitiated: wasUserInitiated)
        }
    }

    private func applyCheckFailure(detail: String, wasUserInitiated: Bool) {
        logInfo("Remote agy version check failed (userInitiated=\(wasUserInitiated)): \(detail)")
        if wasUserInitiated {
            updateState = .checkFailed(detail)
            updateNoticeText = "检查更新失败：\(detail)"
            updateNoticeIsError = true
            onStateChanged?()
            return
        }

        // Background fault tolerance: preserve already-known valid states, only mark checkFailed when unknown/checking/checkFailed.
        switch updateState {
        case .unknown, .checking, .checkFailed:
            updateState = .checkFailed(detail)
            onStateChanged?()
        case .upToDate, .updateAvailable, .updated, .updating, .updateFailed:
            break
        }
    }

    /// Executes `agy update`. Guarded so it can ONLY run when an update is confirmed available or retrying a failed update.
    func triggerCLIUpdate() {
        guard !isUpdatingCLI else { return }
        guard updateState.canTriggerInstall else {
            logInfo("Ignored triggerCLIUpdate because current state does not allow install: \(updateState.badgeTitle)")
            return
        }

        let targetLatest: String?
        switch updateState {
        case .updateAvailable(let latest, _):
            targetLatest = latest ?? latestRemoteVersion
        case .updateFailed(_, let latest):
            targetLatest = latest ?? latestRemoteVersion
        default:
            targetLatest = latestRemoteVersion
        }

        isUpdatingCLI = true
        isCheckingUpdate = false
        activeCheckIsUserInitiated = false
        noticeDismissWorkItem?.cancel()
        updateState = .updating
        if let targetLatest, !targetLatest.isEmpty {
            updateNoticeText = "正在更新 Antigravity CLI 至 \(targetLatest)…"
        } else {
            updateNoticeText = "正在更新 Antigravity CLI…"
        }
        updateNoticeIsError = false
        onStateChanged?()

        let prevVersion = cliVersion
        runCLIUpdateHandler(prevVersion) { [weak self] newState, newVersion in
            Self.runOnMainActor { [weak self] in
                guard let self else { return }
                self.isUpdatingCLI = false
                let trimmedVersion = newVersion.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedVersion.isEmpty && trimmedVersion != "CLI" {
                    self.cliVersion = trimmedVersion
                }

                let resolvedState: CLIUpdateState
                switch newState {
                case .updateFailed(let reason, let latest):
                    resolvedState = .updateFailed(reason: reason, latestVersion: latest ?? targetLatest)
                default:
                    resolvedState = newState
                }
                self.updateState = resolvedState

                switch resolvedState {
                case .upToDate(let v):
                    self.updateNoticeText = "当前已是最新版本（\(v)）"
                    self.updateNoticeIsError = false
                    self.scheduleClearUpdateNotice(after: 4.5)
                case .updated(_, let msg):
                    self.updateNoticeText = msg
                    self.updateNoticeIsError = false
                    self.scheduleClearUpdateNotice(after: 8.0)
                case .updateFailed(let err, _):
                    self.updateNoticeText = "CLI 更新失败：\(err)"
                    self.updateNoticeIsError = true
                default:
                    self.updateNoticeText = nil
                    self.updateNoticeIsError = false
                }
                self.onStateChanged?()
            }
        }
    }

    func refresh(reason: String) {
        guard !isRefreshing else {
            logInfo("Ignored refresh (\(reason)) for \(id): already refreshing")
            return
        }

        isRefreshing = true
        onStateChanged?()
        logInfo("Starting usage refresh for \(id) (reason=\(reason))")

        if !isUpdatingCLI {
            syncCLIVersion(forceRefresh: true, triggerRemoteCheck: true, remoteCheckUserInitiated: false)
        }

        fetchUsageHandler { [weak self] result in
            Self.runOnMainActor { [weak self] in
                guard let self else { return }
                self.isRefreshing = false
                switch result {
                case .success(let snapshot):
                    self.currentSnapshot = snapshot
                    self.lastErrorMessage = nil
                case .failure(let error):
                    if case AgyRunnerError.alreadyRunning = error {
                        // Keep previous state intact
                    } else {
                        self.lastErrorMessage = error.localizedDescription
                    }
                }
                self.onStateChanged?()
            }
        }
    }

    func makeSummary(now: Date) -> ProviderSummary {
        let g5 = currentSnapshot?.gemini5h
        let g5Tone = g5.map { QuotaTone.from(percent: $0.remainingPercent) } ?? .normal
        let gw = currentSnapshot?.geminiWeekly

        let expandedCards: [ProviderExpandedCardSummary] = [
            ProviderExpandedCardSummary(
                iconName: "googlegemini",
                label: "5h",
                percent: g5?.remainingPercent,
                countdown: g5?.countdownText(now: now, compact: true),
                style: .primaryTone(g5Tone)
            ),
            ProviderExpandedCardSummary(
                iconName: "calendar-days",
                label: "周",
                percent: gw?.remainingPercent,
                countdown: gw?.countdownText(now: now, compact: true),
                style: .weekly
            )
        ]

        let cwPct = currentSnapshot?.claudeWeekly?.remainingPercent
        let topText: String
        let topIsDanger: Bool
        let topIsMuted: Bool
        if let cwPct {
            topText = String(format: "周 %.0f%%", cwPct)
            topIsDanger = cwPct <= 15.0
            topIsMuted = false
        } else {
            topText = "周 --%"
            topIsDanger = false
            topIsMuted = true
        }

        let bottomText: String
        let bottomIsDanger: Bool
        let bottomIsMuted: Bool
        if let c5 = currentSnapshot?.claude5h {
            if c5.isDisabled {
                bottomText = "5h 暂停"
                bottomIsDanger = false
                bottomIsMuted = true
            } else {
                bottomText = String(format: "5h %.0f%%", c5.remainingPercent)
                bottomIsDanger = c5.remainingPercent <= 15.0
                bottomIsMuted = false
            }
        } else {
            bottomText = "5h --"
            bottomIsDanger = false
            bottomIsMuted = true
        }

        let claudeChip = ProviderSecondaryChipSummary(
            iconName: "anthropic",
            topText: topText,
            topIsDanger: topIsDanger,
            topIsMuted: topIsMuted,
            bottomText: bottomText,
            bottomIsDanger: bottomIsDanger,
            bottomIsMuted: bottomIsMuted
        )

        return ProviderSummary(
            providerID: id,
            providerName: displayName,
            productIconName: productIconName,
            pillTag: "5h",
            primaryPercent: currentSnapshot?.primaryPercent,
            primaryCountdown: g5?.countdownText(now: now, compact: true),
            tone: currentSnapshot?.primaryTone ?? .normal,
            isRefreshing: isRefreshing,
            expandedCards: expandedCards,
            secondaryChip: claudeChip
        )
    }

    func makeContentViewController() -> any ProviderContentViewController {
        AntigravityContentViewController(provider: self)
    }

    private func scheduleClearUpdateNotice(after seconds: TimeInterval) {
        noticeDismissWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isUpdatingCLI else { return }
                self.updateNoticeText = nil
                self.updateNoticeIsError = false
                self.onStateChanged?()
            }
        }
        noticeDismissWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private nonisolated static func runOnMainActor(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in
                work()
            }
        }
    }
}
