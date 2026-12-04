import AppKit
import QuartzCore

@MainActor
final class TouchBarManager: NSObject, NSTouchBarDelegate {
    private let trayItemIdentifier = NSTouchBarItem.Identifier("com.yuyu.neonbar.controlstrip.pill")
    private let expandedContainerIdentifier = NSTouchBarItem.Identifier("com.yuyu.neonbar.expanded.container")

    // Strong references prevent ARC deallocation of Control Strip & modal items
    private var trayItem: NSCustomTouchBarItem?
    private var pillView: TouchBarPillView?
    private var expandedTouchBar: NSTouchBar?
    private var expandedView: TouchBarExpandedView?

    private var currentSummary: ProviderSummary?
    private(set) var isRegistered: Bool = false
    private var observersInstalled: Bool = false
    private var reassertWorkItems: [DispatchWorkItem] = []

    var onRequestRefresh: (() -> Void)?

    func registerControlStrip() {
        let bridge = TouchBarBridge.shared
        guard bridge.isAvailable else {
            AppLogger.shared.warn("Touch Bar private symbols unavailable; degrading gracefully to Menu Bar only.")
            isRegistered = false
            return
        }

        bridge.setModalShowsCloseBoxWhenFrontMost(true)

        if pillView == nil {
            let pill = TouchBarPillView()
            pill.onTap = { [weak self] in
                self?.presentExpandedBar()
            }
            self.pillView = pill
        }

        if trayItem == nil, let pill = pillView {
            let item = NSCustomTouchBarItem(identifier: trayItemIdentifier)
            item.view = pill
            self.trayItem = item
        }

        guard let item = trayItem else { return }

        bridge.addSystemTrayItem(item)
        bridge.setControlStripPresence(true, for: trayItemIdentifier)
        isRegistered = true
        installPersistenceObservers()
        AppLogger.shared.info("Touch Bar Control Strip pill registered successfully (identifier=\(trayItemIdentifier.rawValue))")

        applyState()
    }

    func reassertControlStripPresence(reason: String) {
        let bridge = TouchBarBridge.shared
        guard bridge.isAvailable, let item = trayItem else { return }
        bridge.setModalShowsCloseBoxWhenFrontMost(true)
        bridge.addSystemTrayItem(item)
        bridge.setControlStripPresence(true, for: trayItemIdentifier)
        isRegistered = true
        applyState()
        AppLogger.shared.info("Re-asserted Touch Bar Control Strip pill presence (reason=\(reason))")
    }

    func unregisterControlStrip() {
        cancelScheduledReasserts()
        removePersistenceObservers()
        guard isRegistered else { return }
        let bridge = TouchBarBridge.shared
        if let bar = expandedTouchBar {
            bridge.dismissSystemModal(bar)
        }
        bridge.setControlStripPresence(false, for: trayItemIdentifier)
        if let item = trayItem {
            bridge.removeSystemTrayItem(item)
        }
        isRegistered = false
        AppLogger.shared.info("Touch Bar Control Strip pill unregistered")
    }

    func update(summary: ProviderSummary?) {
        self.currentSummary = summary
        applyState()
    }

    private func applyState() {
        pillView?.update(summary: currentSummary)
        expandedView?.update(summary: currentSummary)
    }

    private func installPersistenceObservers() {
        guard !observersInstalled else { return }
        observersInstalled = true

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(handleSystemWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleSystemWake(_:)), name: NSWorkspace.screensDidWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(handleAppLaunched(_:)), name: NSWorkspace.didLaunchApplicationNotification, object: nil)

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleScreenUnlocked(_:)),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
    }

    private func removePersistenceObservers() {
        guard observersInstalled else { return }
        observersInstalled = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private func cancelScheduledReasserts() {
        reassertWorkItems.forEach { $0.cancel() }
        reassertWorkItems.removeAll()
    }

    private func scheduleReassert(reason: String) {
        cancelScheduledReasserts()
        for delay in [0.6, 1.8] {
            let item = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.reassertControlStripPresence(reason: "\(reason)+\(delay)s")
                }
            }
            reassertWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    @objc private func handleSystemWake(_ notification: Notification) {
        scheduleReassert(reason: notification.name.rawValue)
    }

    @objc private func handleScreenUnlocked(_ notification: Notification) {
        scheduleReassert(reason: "screenIsUnlocked")
    }

    @objc private func handleAppLaunched(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.apple.controlstrip" else {
            return
        }
        AppLogger.shared.info("Detected ControlStrip launch/restart (pid=\(app.processIdentifier)); scheduling pill re-registration")
        scheduleReassert(reason: "ControlStrip-restarted")
    }

    private func presentExpandedBar() {
        guard TouchBarBridge.shared.isAvailable else { return }
        if expandedTouchBar == nil {
            let bar = NSTouchBar()
            bar.delegate = self
            bar.defaultItemIdentifiers = [expandedContainerIdentifier]
            self.expandedTouchBar = bar
        }
        guard let bar = expandedTouchBar else { return }
        applyState()
        TouchBarBridge.shared.presentSystemModal(bar, systemTrayItemIdentifier: trayItemIdentifier)
        AppLogger.shared.info("Presented expanded Touch Bar modal strip")
    }

    private func dismissExpandedBar() {
        guard let bar = expandedTouchBar else { return }
        TouchBarBridge.shared.dismissSystemModal(bar)
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        guard identifier == expandedContainerIdentifier else { return nil }
        let view = TouchBarExpandedView()
        view.onTapBrand = { [weak self] in
            self?.dismissExpandedBar()
        }
        view.onTapRefresh = { [weak self] in
            self?.onRequestRefresh?()
        }
        view.update(summary: currentSummary)
        self.expandedView = view

        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = view
        return item
    }
}

// MARK: - Collapsed Control Strip Pill View (55.5 x 30 pt slot)

@MainActor
private final class TouchBarPillView: NSView {
    var onTap: (() -> Void)?

    private let bgGradient = CAGradientLayer()
    private let borderLayer = CALayer()
    private let microTrack = CALayer()
    private let microFill = CAGradientLayer()

    private let topRowStack = NSStackView()
    private let logoView = NSImageView()
    private let tagLabel = NSTextField(labelWithString: "5h")
    private let valueLabel = NSTextField(labelWithString: "--%")
    private let spinnerView = RotatingIconView(
        image: IconStore.shared.svg(named: "refresh-cw", hexColor: "#FDF4FF", pointSize: 11),
        size: 11
    )

    private var currentIconName: String = ""
    private var currentPercent: Double?
    private var currentTone: QuotaTone = .normal
    private var lastLoggedWidth: CGFloat = -1

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 56, height: 30))
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 56, height: 30)
    }

    private func setupUI() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true

        bgGradient.startPoint = CGPoint(x: 0, y: 1)
        bgGradient.endPoint = CGPoint(x: 1, y: 0)
        bgGradient.colors = Theme.pillGradient(for: .normal)
        layer?.addSublayer(bgGradient)

        borderLayer.cornerRadius = 6
        borderLayer.borderWidth = 1.0
        borderLayer.borderColor = Theme.pillBorderColor(for: .normal)
        layer?.addSublayer(borderLayer)

        microTrack.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        layer?.addSublayer(microTrack)

        microFill.startPoint = CGPoint(x: 0, y: 0.5)
        microFill.endPoint = CGPoint(x: 1, y: 0.5)
        microFill.cornerRadius = 1.25
        microFill.colors = Theme.quotaGradient(for: .normal)
        microTrack.addSublayer(microFill)

        logoView.translatesAutoresizingMaskIntoConstraints = false
        logoView.image = IconStore.shared.agyGlyph(size: NSSize(width: 10, height: 10))
        logoView.imageScaling = .scaleProportionallyDown

        tagLabel.translatesAutoresizingMaskIntoConstraints = false
        tagLabel.font = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
        tagLabel.textColor = Theme.textSecondary
        tagLabel.lineBreakMode = .byClipping

        topRowStack.orientation = .horizontal
        topRowStack.alignment = .centerY
        topRowStack.spacing = 3
        topRowStack.translatesAutoresizingMaskIntoConstraints = false
        topRowStack.addArrangedSubview(logoView)
        topRowStack.addArrangedSubview(tagLabel)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .bold)
        valueLabel.textColor = Theme.pillTextColor(for: .normal)
        valueLabel.alignment = .center
        valueLabel.lineBreakMode = .byClipping
        valueLabel.allowsDefaultTighteningForTruncation = true
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        spinnerView.isHidden = true

        addSubview(topRowStack)
        addSubview(valueLabel)
        addSubview(spinnerView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 52),

            logoView.widthAnchor.constraint(equalToConstant: 10),
            logoView.heightAnchor.constraint(equalToConstant: 10),

            topRowStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            topRowStack.topAnchor.constraint(equalTo: topAnchor, constant: 2.5),

            valueLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            valueLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            valueLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3.5),

            spinnerView.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinnerView.centerYAnchor.constraint(equalTo: valueLabel.centerYAnchor)
        ])

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(click)
    }

    @objc private func handleTap() {
        onTap?()
    }

    override func layout() {
        super.layout()
        bgGradient.frame = bounds
        borderLayer.frame = bounds
        microTrack.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 2.5)
        let frac = CGFloat(max(0.0, min(100.0, currentPercent ?? 0)) / 100.0)
        microFill.frame = CGRect(x: 0, y: 0, width: bounds.width * frac, height: 2.5)

        if bounds.width > 0 && abs(bounds.width - lastLoggedWidth) > 0.5 {
            lastLoggedWidth = bounds.width
            AppLogger.shared.info(
                String(format: "TouchBarPillView actual bounds: %.1f x %.1f pt", bounds.width, bounds.height)
            )
            fitLabelToBounds()
        }
    }

    func update(summary: ProviderSummary?) {
        let iconName = summary?.productIconName ?? "agy_glyph_128.png"
        if iconName != currentIconName {
            currentIconName = iconName
            logoView.image = IconStore.shared.productIcon(named: iconName, size: NSSize(width: 10, height: 10))
        }
        tagLabel.stringValue = summary?.pillTag ?? "5h"

        let pct = summary?.primaryPercent
        currentPercent = pct
        currentTone = summary?.tone ?? .normal

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgGradient.colors = Theme.pillGradient(for: currentTone)
        borderLayer.borderColor = Theme.pillBorderColor(for: currentTone)
        microFill.colors = Theme.quotaGradient(for: currentTone)
        let frac = CGFloat(max(0.0, min(100.0, pct ?? 0)) / 100.0)
        microFill.frame = CGRect(x: 0, y: 0, width: bounds.width * frac, height: 2.5)
        CATransaction.commit()

        valueLabel.textColor = Theme.pillTextColor(for: currentTone)

        if summary?.isRefreshing == true {
            valueLabel.isHidden = true
            spinnerView.isHidden = false
            spinnerView.setSpinning(true)
        } else {
            spinnerView.setSpinning(false)
            spinnerView.isHidden = true
            valueLabel.isHidden = false
            fitLabelToBounds()
        }

        if currentTone == .danger && pct != nil {
            startDangerPulse()
        } else {
            borderLayer.removeAnimation(forKey: "dangerPulse")
        }
    }

    private func fitLabelToBounds() {
        let pct = currentPercent
        let twoDecimalText: String
        if let pct {
            twoDecimalText = pct >= 99.95 ? "100.0%" : UsageFormatter.formatPercent(pct, decimals: 2)
        } else {
            twoDecimalText = "--%"
        }

        let effectiveWidth = bounds.width > 0 ? bounds.width : 55.5
        let availableTextWidth = max(36, effectiveWidth - 4)
        for pt in [11.0, 10.5, 10.0, 9.5, 9.0] as [CGFloat] {
            let font = NSFont.monospacedDigitSystemFont(ofSize: pt, weight: .bold)
            let needed = (twoDecimalText as NSString).size(withAttributes: [.font: font]).width
            if needed <= availableTextWidth {
                valueLabel.font = font
                valueLabel.stringValue = twoDecimalText
                return
            }
        }

        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .bold)
        valueLabel.stringValue = UsageFormatter.formatPercent(pct, decimals: 1)
    }

    private func startDangerPulse() {
        if borderLayer.animation(forKey: "dangerPulse") != nil { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.45
        anim.duration = 1.1
        anim.autoreverses = true
        anim.repeatCount = .infinity
        borderLayer.add(anim, forKey: "dangerPulse")
    }
}

// MARK: - Expanded Full-Strip Touch Bar View

@MainActor
private final class TouchBarExpandedView: NSView {
    var onTapBrand: (() -> Void)?
    var onTapRefresh: (() -> Void)?

    private let brandChip = TouchBarBrandChip()
    private let primaryCard = TouchBarMetricCard(iconName: "googlegemini", label: "5h")
    private let secondaryCard = TouchBarMetricCard(iconName: "calendar-days", label: "周")
    private let secondaryChip = TouchBarSecondaryChip()
    private let refreshButton = TouchBarRefreshButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 720, height: 30))
        setupUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupUI() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        brandChip.onTap = { [weak self] in self?.onTapBrand?() }
        refreshButton.onTap = { [weak self] in self?.onTapRefresh?() }

        let stack = NSStackView(views: [
            brandChip,
            primaryCard,
            secondaryCard,
            secondaryChip,
            refreshButton
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = 6
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let preferredWidth = widthAnchor.constraint(equalToConstant: 820)
        preferredWidth.priority = .defaultLow

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 580),
            preferredWidth,

            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),

            brandChip.widthAnchor.constraint(equalToConstant: 34),
            secondaryChip.widthAnchor.constraint(equalToConstant: 72),
            refreshButton.widthAnchor.constraint(equalToConstant: 70),
            primaryCard.widthAnchor.constraint(equalTo: secondaryCard.widthAnchor)
        ])
    }

    func update(summary: ProviderSummary?) {
        brandChip.setIcon(named: summary?.productIconName ?? "agy_glyph_128.png")

        let cards = summary?.expandedCards ?? []
        if let first = cards.first {
            primaryCard.isHidden = false
            primaryCard.apply(card: first)
        } else {
            primaryCard.update(
                iconName: "googlegemini",
                label: summary?.pillTag ?? "5h",
                percent: summary?.primaryPercent,
                countdown: summary?.primaryCountdown,
                colors: Theme.quotaGradient(for: summary?.tone ?? .normal),
                glow: Theme.quotaGlow(for: summary?.tone ?? .normal)
            )
        }

        if cards.count >= 2 {
            secondaryCard.isHidden = false
            secondaryCard.apply(card: cards[1])
        } else {
            secondaryCard.isHidden = true
        }

        if let chip = summary?.secondaryChip {
            secondaryChip.isHidden = false
            secondaryChip.update(chip: chip)
        } else {
            secondaryChip.isHidden = true
        }

        refreshButton.setRefreshing(summary?.isRefreshing ?? false)
    }
}

@MainActor
private final class TouchBarBrandChip: NSView {
    var onTap: (() -> Void)?
    private let grad = CAGradientLayer()
    private let iconView = NSImageView()
    private var currentIconName: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = Theme.tbBrandBorder
        layer?.masksToBounds = true

        grad.startPoint = CGPoint(x: 0, y: 1)
        grad.endPoint = CGPoint(x: 1, y: 0)
        grad.colors = [Theme.tbBrandStart, Theme.tbBrandEnd]
        layer?.addSublayer(grad)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        setIcon(named: "agy_glyph_128.png")
        addSubview(iconView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 17),
            iconView.heightAnchor.constraint(equalToConstant: 17)
        ])

        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleTap)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func handleTap() { onTap?() }

    func setIcon(named name: String) {
        guard currentIconName != name else { return }
        currentIconName = name
        iconView.image = IconStore.shared.productIcon(named: name, size: NSSize(width: 17, height: 17))
    }

    override func layout() {
        super.layout()
        grad.frame = bounds
    }
}

@MainActor
private final class TouchBarMetricCard: NSView {
    private let bgGrad = CAGradientLayer()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "--%")
    private let subLabel = NSTextField(labelWithString: "")
    private let progressBar = GradientProgressBar(height: 4.5, cornerRadius: 2.25)
    private var currentIconName: String = ""

    init(iconName: String, label: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = Theme.tbCardBorder
        layer?.masksToBounds = true

        bgGrad.startPoint = CGPoint(x: 0.5, y: 1)
        bgGrad.endPoint = CGPoint(x: 0.5, y: 0)
        bgGrad.colors = [Theme.tbCardTop, Theme.tbCardBottom]
        layer?.addSublayer(bgGrad)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        setIcon(iconName)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = label
        titleLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        titleLabel.textColor = Theme.textSecondary
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
        valueLabel.textColor = Theme.textPureWhite
        valueLabel.alignment = .right
        valueLabel.lineBreakMode = .byClipping
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        subLabel.textColor = Theme.textMuted
        subLabel.alignment = .right
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(valueLabel)
        addSubview(subLabel)
        addSubview(progressBar)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            iconView.widthAnchor.constraint(equalToConstant: 11),
            iconView.heightAnchor.constraint(equalToConstant: 11),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            titleLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            subLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            subLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            valueLabel.trailingAnchor.constraint(equalTo: subLabel.leadingAnchor, constant: -3),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 4),
            valueLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            progressBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            progressBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            progressBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        bgGrad.frame = bounds
    }

    private func setIcon(_ iconName: String) {
        guard currentIconName != iconName else { return }
        currentIconName = iconName
        iconView.image = IconStore.shared.svg(named: iconName, hexColor: "#F472B6", pointSize: 11)
    }

    func apply(card: ProviderExpandedCardSummary) {
        let colors: [CGColor]
        let glow: CGColor
        switch card.style {
        case .primaryTone(let tone):
            colors = Theme.quotaGradient(for: tone)
            glow = Theme.quotaGlow(for: tone)
        case .weekly:
            colors = Theme.weeklyGradient
            glow = Theme.weeklyGlow
        }
        update(
            iconName: card.iconName,
            label: card.label,
            percent: card.percent,
            countdown: card.countdown,
            colors: colors,
            glow: glow
        )
    }

    func update(iconName: String, label: String, percent: Double?, countdown: String?, colors: [CGColor], glow: CGColor) {
        setIcon(iconName)
        titleLabel.stringValue = label
        valueLabel.stringValue = UsageFormatter.formatPercent(percent, decimals: 2)
        if let countdown, !countdown.isEmpty, countdown != "--" {
            subLabel.stringValue = "(\(countdown))"
        } else {
            subLabel.stringValue = ""
        }
        progressBar.update(percent: percent ?? 0, colors: colors, glowColor: glow)
    }
}

@MainActor
private final class TouchBarSecondaryChip: NSView {
    private let bgGrad = CAGradientLayer()
    private let iconView = NSImageView()
    private let topLabel = NSTextField(labelWithString: "周 --%")
    private let bottomLabel = NSTextField(labelWithString: "5h --")
    private var currentIconName: String = ""

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = Theme.tbCardBorder
        layer?.masksToBounds = true

        bgGrad.startPoint = CGPoint(x: 0.5, y: 1)
        bgGrad.endPoint = CGPoint(x: 0.5, y: 0)
        bgGrad.colors = [Theme.tbCardTop, Theme.tbCardBottom]
        layer?.addSublayer(bgGrad)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        setIcon("anthropic")

        topLabel.translatesAutoresizingMaskIntoConstraints = false
        topLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .bold)
        topLabel.textColor = Theme.textDanger
        topLabel.lineBreakMode = .byClipping

        bottomLabel.translatesAutoresizingMaskIntoConstraints = false
        bottomLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
        bottomLabel.textColor = Theme.textMuted
        bottomLabel.alignment = .center
        bottomLabel.lineBreakMode = .byClipping

        addSubview(iconView)
        addSubview(topLabel)
        addSubview(bottomLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            iconView.widthAnchor.constraint(equalToConstant: 9.5),
            iconView.heightAnchor.constraint(equalToConstant: 9.5),

            topLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 3),
            topLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -5),
            topLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            bottomLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            bottomLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        bgGrad.frame = bounds
    }

    private func setIcon(_ iconName: String) {
        guard currentIconName != iconName else { return }
        currentIconName = iconName
        iconView.image = IconStore.shared.svg(named: iconName, hexColor: "#F9A8D4", pointSize: 9.5)
    }

    func update(chip: ProviderSecondaryChipSummary) {
        setIcon(chip.iconName)
        topLabel.stringValue = chip.topText
        topLabel.textColor = chip.topIsMuted ? Theme.textMuted : (chip.topIsDanger ? Theme.textDanger : Theme.textPureWhite)

        bottomLabel.stringValue = chip.bottomText
        bottomLabel.textColor = chip.bottomIsMuted ? Theme.textMuted : (chip.bottomIsDanger ? Theme.textDanger : Theme.textSecondary)
    }
}

@MainActor
private final class TouchBarRefreshButton: NSView {
    var onTap: (() -> Void)?
    private let bgGrad = CAGradientLayer()
    private let iconView = RotatingIconView(
        image: IconStore.shared.svg(named: "refresh-cw", hexColor: "#FDF4FF", pointSize: 12),
        size: 12
    )
    private let titleLabel = NSTextField(labelWithString: "刷新")
    private var isRefreshing = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.borderColor = Theme.refreshBorder.cgColor
        layer?.masksToBounds = true

        bgGrad.startPoint = CGPoint(x: 0, y: 1)
        bgGrad.endPoint = CGPoint(x: 1, y: 0)
        bgGrad.colors = [Theme.refreshGradStart.cgColor, Theme.refreshGradEnd.cgColor]
        layer?.addSublayer(bgGrad)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        titleLabel.textColor = Theme.color(0xFDF4FF)

        addSubview(iconView)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),

            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleTap)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func handleTap() {
        guard !isRefreshing else { return }
        onTap?()
    }

    override func layout() {
        super.layout()
        bgGrad.frame = bounds
    }

    func setRefreshing(_ refreshing: Bool) {
        isRefreshing = refreshing
        titleLabel.stringValue = refreshing ? "刷新中" : "刷新"
        alphaValue = refreshing ? 0.78 : 1.0
        iconView.setSpinning(refreshing)
    }
}
