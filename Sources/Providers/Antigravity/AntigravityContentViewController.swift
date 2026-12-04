import AppKit
import QuartzCore

@MainActor
final class AntigravityContentViewController: NSViewController, ProviderContentViewController {
    var onPreferredSizeChanged: (() -> Void)?

    private weak var provider: AntigravityProvider?

    private let stack = NSStackView()
    private let versionLabel = NSTextField(labelWithString: "Antigravity CLI")
    private let actionStack = NSStackView()
    private let checkUpdateButton = PopoverCLIActionButton(role: .check)
    private let installUpdateButton = PopoverCLIActionButton(role: .install)

    private let noticeBanner = NSView()
    private let noticeLabel = NSTextField(wrappingLabelWithString: "")

    private let gemini5hRow = PopoverQuotaRow(iconName: "clock", title: "5 小时剩余")
    private let geminiWeeklyRow = PopoverQuotaRow(iconName: "calendar-days", title: "每周剩余")
    private let claude5hRow = PopoverQuotaRow(iconName: "clock", title: "5 小时剩余")
    private let claudeWeeklyRow = PopoverQuotaRow(iconName: "calendar-days", title: "每周剩余")

    private var geminiCardView: NSView?
    private var claudeCardView: NSView?

    init(provider: AntigravityProvider) {
        self.provider = provider
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var layoutDiagnosticsSummary: String {
        let gH = Int(geminiCardView?.frame.height ?? 0)
        let cH = Int(claudeCardView?.frame.height ?? 0)
        return "geminiCard=\(gH)pt, claudeCard=\(cH)pt, bannerVisible=\(!noticeBanner.isHidden)"
    }

    var isCheckButtonHidden: Bool { checkUpdateButton.isHidden }
    var checkButtonTitle: String { checkUpdateButton.displayedTitle }
    var isInstallButtonHidden: Bool { installUpdateButton.isHidden }
    var installButtonTitle: String { installUpdateButton.displayedTitle }
    var isInstallButtonHighlighted: Bool { installUpdateButton.isHighlightedState }

    func simulateTapCheckButton() {
        guard !checkUpdateButton.isHidden else { return }
        checkUpdateButton.performTapForTesting()
    }

    func simulateTapInstallButton() {
        guard !installUpdateButton.isHidden else { return }
        installUpdateButton.performTapForTesting()
    }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.setContentHuggingPriority(.required, for: .vertical)
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupLayout()
        reloadFromProvider(now: Date())
    }

    private func setupLayout() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.detachesHiddenViews = true
        stack.setHuggingPriority(.required, for: .vertical)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // 1. Lightweight Provider Subbar (Antigravity CLI · vX.Y.Z + Split Check / Install Action Pill)
        let subbar = NSView()
        subbar.translatesAutoresizingMaskIntoConstraints = false

        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        versionLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        versionLabel.textColor = Theme.textSubtle
        versionLabel.lineBreakMode = .byTruncatingTail
        versionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        checkUpdateButton.onTap = { [weak self] in
            self?.provider?.checkForUpdates(userInitiated: true)
        }
        installUpdateButton.onTap = { [weak self] in
            self?.provider?.triggerCLIUpdate()
        }
        installUpdateButton.isHidden = true

        actionStack.orientation = .horizontal
        actionStack.alignment = .centerY
        actionStack.spacing = 0
        actionStack.detachesHiddenViews = true
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionStack.setContentHuggingPriority(.required, for: .horizontal)
        actionStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionStack.addArrangedSubview(checkUpdateButton)
        actionStack.addArrangedSubview(installUpdateButton)

        subbar.addSubview(versionLabel)
        subbar.addSubview(actionStack)

        NSLayoutConstraint.activate([
            subbar.heightAnchor.constraint(equalToConstant: 18),
            versionLabel.leadingAnchor.constraint(equalTo: subbar.leadingAnchor, constant: 2),
            versionLabel.centerYAnchor.constraint(equalTo: subbar.centerYAnchor),
            versionLabel.trailingAnchor.constraint(lessThanOrEqualTo: actionStack.leadingAnchor, constant: -6),

            actionStack.trailingAnchor.constraint(equalTo: subbar.trailingAnchor, constant: -1),
            actionStack.centerYAnchor.constraint(equalTo: subbar.centerYAnchor)
        ])

        stack.addArrangedSubview(subbar)
        subbar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 2. Notice / Error Banner
        setupNoticeBanner()
        stack.addArrangedSubview(noticeBanner)
        noticeBanner.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 3. Gemini Model Group Card
        let geminiCard = PopoverCardFactory.makeSectionCard(
            iconName: "googlegemini",
            title: "Gemini 模型组",
            rows: [gemini5hRow, geminiWeeklyRow]
        )
        self.geminiCardView = geminiCard
        stack.addArrangedSubview(geminiCard)
        geminiCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        // 4. Claude & GPT Model Group Card
        let claudeCard = PopoverCardFactory.makeSectionCard(
            iconName: "anthropic",
            title: "Claude & GPT 模型组",
            rows: [claude5hRow, claudeWeeklyRow]
        )
        self.claudeCardView = claudeCard
        stack.addArrangedSubview(claudeCard)
        claudeCard.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func setupNoticeBanner() {
        noticeBanner.translatesAutoresizingMaskIntoConstraints = false
        noticeBanner.wantsLayer = true
        noticeBanner.layer?.cornerRadius = 8
        noticeBanner.layer?.borderWidth = 1
        noticeBanner.isHidden = true

        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        noticeLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        noticeLabel.maximumNumberOfLines = 2
        noticeBanner.addSubview(noticeLabel)

        NSLayoutConstraint.activate([
            noticeLabel.leadingAnchor.constraint(equalTo: noticeBanner.leadingAnchor, constant: 9),
            noticeLabel.trailingAnchor.constraint(equalTo: noticeBanner.trailingAnchor, constant: -9),
            noticeLabel.topAnchor.constraint(equalTo: noticeBanner.topAnchor, constant: 6),
            noticeLabel.bottomAnchor.constraint(equalTo: noticeBanner.bottomAnchor, constant: -6)
        ])
    }

    func reloadFromProvider(now: Date) {
        guard let provider else { return }

        versionLabel.stringValue = "Antigravity CLI · \(provider.cliVersion)"
        let state = provider.updateState
        if state.showsInstallButton {
            checkUpdateButton.isHidden = true
            installUpdateButton.isHidden = false
            installUpdateButton.apply(state: state)
        } else {
            installUpdateButton.isHidden = true
            checkUpdateButton.isHidden = false
            checkUpdateButton.apply(state: state)
        }

        let wasBannerHidden = noticeBanner.isHidden
        renderBanner(provider: provider)

        let snapshot = provider.currentSnapshot

        let g5 = snapshot?.gemini5h
        let g5Tone = g5.map { QuotaTone.from(percent: $0.remainingPercent) } ?? .normal
        gemini5hRow.update(
            percent: g5?.remainingPercent,
            countdown: g5?.refreshCountdownText(now: now, compact: false),
            colors: Theme.quotaGradient(for: g5Tone),
            glow: Theme.quotaGlow(for: g5Tone)
        )

        let gw = snapshot?.geminiWeekly
        geminiWeeklyRow.update(
            percent: gw?.remainingPercent,
            countdown: gw?.refreshCountdownText(now: now, compact: false),
            colors: Theme.weeklyGradient,
            glow: Theme.weeklyGlow
        )

        if let c5 = snapshot?.claude5h {
            if c5.isDisabled {
                claude5hRow.updateDisabled(
                    statusText: "已暂停",
                    reasonText: "周额度耗尽，暂不适用"
                )
            } else {
                let c5Tone = QuotaTone.from(percent: c5.remainingPercent)
                claude5hRow.update(
                    percent: c5.remainingPercent,
                    countdown: c5.refreshCountdownText(now: now, compact: false),
                    colors: Theme.quotaGradient(for: c5Tone),
                    glow: Theme.quotaGlow(for: c5Tone)
                )
            }
        } else if snapshot != nil {
            claude5hRow.updateDisabled(statusText: "--", reasonText: "上游未返回")
        } else {
            claude5hRow.update(percent: nil, countdown: nil, colors: Theme.weeklyGradient, glow: Theme.weeklyGlow)
        }

        let cw = snapshot?.claudeWeekly
        let cwPct = cw?.remainingPercent ?? 0
        let cwColors = cwPct <= 15.0 ? Theme.claudeDangerGradient : Theme.weeklyGradient
        let cwGlow = cwPct <= 15.0 ? Theme.quotaGlow(for: .danger) : Theme.weeklyGlow
        claudeWeeklyRow.update(
            percent: cw?.remainingPercent,
            countdown: cw?.refreshCountdownText(now: now, compact: false),
            colors: cwColors,
            glow: cwGlow
        )

        if wasBannerHidden != noticeBanner.isHidden {
            onPreferredSizeChanged?()
        }
    }

    private func renderBanner(provider: AntigravityProvider) {
        if let notice = provider.updateNoticeText, !notice.isEmpty {
            noticeLabel.stringValue = notice
            if provider.updateNoticeIsError {
                noticeBanner.layer?.backgroundColor = Theme.color(0xFB7185, alpha: 0.14).cgColor
                noticeBanner.layer?.borderColor = Theme.color(0xFB7185, alpha: 0.36).cgColor
                noticeLabel.textColor = Theme.color(0xFECDD3)
            } else {
                noticeBanner.layer?.backgroundColor = Theme.color(0xC084FC, alpha: 0.16).cgColor
                noticeBanner.layer?.borderColor = Theme.color(0xE879F9, alpha: 0.36).cgColor
                noticeLabel.textColor = Theme.color(0xF5D0FE)
            }
            noticeBanner.isHidden = false
            return
        }

        if let err = provider.lastErrorMessage, !err.isEmpty {
            noticeLabel.stringValue = err
            noticeBanner.layer?.backgroundColor = Theme.color(0xFB7185, alpha: 0.14).cgColor
            noticeBanner.layer?.borderColor = Theme.color(0xFB7185, alpha: 0.36).cgColor
            noticeLabel.textColor = Theme.color(0xFECDD3)
            noticeBanner.isHidden = false
            return
        }

        noticeBanner.isHidden = true
    }
}

@MainActor
private final class PopoverCLIActionButton: NSView {
    enum Role {
        case check
        case install
    }

    var onTap: (() -> Void)?

    private let role: Role
    private let bgGrad = CAGradientLayer()
    private let label = NSTextField(labelWithString: "检查更新")
    private var currentState: CLIUpdateState = .unknown
    private var isHovered = false
    private var tracking: NSTrackingArea?

    var displayedTitle: String { label.stringValue }
    var isHighlightedState: Bool { currentState.isHighlighted }

    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.masksToBounds = true

        bgGrad.startPoint = CGPoint(x: 0, y: 1)
        bgGrad.endPoint = CGPoint(x: 1, y: 0)
        bgGrad.isHidden = true
        layer?.addSublayer(bgGrad)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 17),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleClick)))
        apply(state: role == .check ? .unknown : .updateAvailable(latestVersion: nil, message: "发现新版本"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgGrad.frame = bounds
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateVisuals()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateVisuals()
    }

    @objc private func handleClick() {
        guard !currentState.isBusy else { return }
        switch role {
        case .check:
            guard currentState.canTriggerCheck else { return }
        case .install:
            guard currentState.canTriggerInstall else { return }
        }
        onTap?()
    }

    func performTapForTesting() {
        handleClick()
    }

    func apply(state: CLIUpdateState) {
        currentState = state
        label.stringValue = state.badgeTitle
        switch state {
        case .unknown:
            toolTip = "点击查询远端最新版本（仅检查，不自动更新）"
        case .checking:
            toolTip = "正在查询 Antigravity CLI 远端最新版本…"
        case .upToDate(let v):
            toolTip = "当前 \(v) 已是最新，点击重新检查远端版本"
        case .updateAvailable(_, let msg):
            toolTip = "\(msg)（点击立即执行 agy update）"
        case .updating:
            toolTip = "正在后台执行 agy update…"
        case .updated(_, let msg):
            toolTip = "\(msg)（点击可再次检查远端版本）"
        case .checkFailed(let err):
            toolTip = "检查更新失败：\(err)（点击重试检查）"
        case .updateFailed(let err, _):
            toolTip = "更新失败：\(err)（点击重试 agy update）"
        }
        updateVisuals()
    }

    private func updateVisuals() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch currentState {
        case .updateAvailable:
            bgGrad.isHidden = false
            bgGrad.colors = isHovered
                ? [Theme.color(0xEC4899, alpha: 0.52).cgColor, Theme.color(0xA855F7, alpha: 0.56).cgColor]
                : [Theme.color(0xEC4899, alpha: 0.36).cgColor, Theme.color(0xA855F7, alpha: 0.42).cgColor]
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = Theme.color(0xF472B6, alpha: isHovered ? 0.92 : 0.78).cgColor
            label.textColor = Theme.color(0xFFF1F2)
        case .checkFailed, .updateFailed:
            bgGrad.isHidden = true
            layer?.backgroundColor = Theme.color(0xFB7185, alpha: isHovered ? 0.30 : 0.18).cgColor
            layer?.borderColor = Theme.color(0xFB7185, alpha: 0.55).cgColor
            label.textColor = Theme.color(0xFECDD3)
        case .updated:
            bgGrad.isHidden = true
            layer?.backgroundColor = Theme.color(0xA855F7, alpha: isHovered ? 0.34 : 0.22).cgColor
            layer?.borderColor = Theme.color(0xE879F9, alpha: 0.55).cgColor
            label.textColor = Theme.color(0xFAF5FF)
        case .updating, .checking:
            bgGrad.isHidden = true
            layer?.backgroundColor = Theme.color(0xC084FC, alpha: 0.16).cgColor
            layer?.borderColor = Theme.color(0xC084FC, alpha: 0.35).cgColor
            label.textColor = Theme.color(0xE9D5FF)
        case .upToDate, .unknown:
            bgGrad.isHidden = true
            layer?.backgroundColor = Theme.color(0xFFFFFF, alpha: isHovered ? 0.11 : 0.06).cgColor
            layer?.borderColor = Theme.color(0xD8B4FE, alpha: isHovered ? 0.38 : 0.22).cgColor
            label.textColor = isHovered ? Theme.textPrimary : Theme.textSecondary
        }
        CATransaction.commit()
        alphaValue = currentState.isBusy ? 0.8 : 1.0
    }
}
