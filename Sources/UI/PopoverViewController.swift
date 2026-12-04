import AppKit
import QuartzCore

@MainActor
final class PopoverViewController: NSViewController {
    var onRequestRefresh: (() -> Void)?
    var onChangeInterval: ((RefreshInterval) -> Void)?
    var onToggleLaunchAtLogin: ((Bool) -> Void)?
    var onRequestQuit: (() -> Void)?
    var onPreferredSizeChanged: ((NSSize) -> Void)?

    private let registry: ProviderRegistry
    private let popoverWidth: CGFloat = 356
    private let rootStack = NSStackView()

    // App Brand Header
    private let refreshButton = PopoverRefreshButton()

    // Provider Group Bar + Provider Content Host
    private let groupBar = ProviderGroupBar()
    private let contentHost = NSView()
    private var contentVCs: [String: any ProviderContentViewController] = [:]
    private var activeContentVC: (any ProviderContentViewController)?

    // Common Footer
    private let updatedLabel = NSTextField(labelWithString: "上次更新：尚未更新")
    private let nextRefreshLabel = NSTextField(labelWithString: "自动刷新：每 15 分钟")
    private let intervalPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let launchSwitch = NeonSwitch(isOn: false, accessibilityLabel: "开机自启")
    private let quitButton = PopoverQuitButton()

    private var lastLoggedLayoutSignature: String = ""

    init(registry: ProviderRegistry) {
        self.registry = registry
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = PopoverCanvasView(frame: NSRect(x: 0, y: 0, width: popoverWidth, height: 100))
        root.appearance = NSAppearance(named: .darkAqua)
        self.view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupLayout()
        syncControlsFromSettings()
        reloadFromRegistry()
        recalculatePreferredSize()
    }

    func reloadFromRegistry(now: Date = Date()) {
        guard isViewLoaded else { return }

        let descriptors = registry.orderedProviders.map {
            ProviderTabDescriptor(id: $0.id, displayName: $0.displayName, productIconName: $0.productIconName)
        }
        groupBar.update(providers: descriptors, selectedID: registry.selectedProviderID)

        if let selected = registry.selectedProvider {
            mountContentIfNeeded(for: selected)
            activeContentVC?.reloadFromProvider(now: now)
            refreshButton.setRefreshing(selected.isRefreshing)
            updatedLabel.stringValue = "上次更新：\(UsageFormatter.formatUpdatedTime(selected.lastUpdatedAt, now: now))"
        } else {
            refreshButton.setRefreshing(false)
            updatedLabel.stringValue = "上次更新：尚未更新"
        }

        nextRefreshLabel.stringValue = SettingsStore.shared.refreshInterval.shortStatus
        recalculatePreferredSize()
    }

    func refreshRelativeTimestamps() {
        reloadFromRegistry(now: Date())
    }

    func syncControlsFromSettings() {
        let interval = SettingsStore.shared.refreshInterval
        if let idx = RefreshInterval.allCases.firstIndex(of: interval) {
            intervalPopup.selectItem(at: idx)
        }
        nextRefreshLabel.stringValue = interval.shortStatus
        launchSwitch.setOn(LaunchAgentManager.isEnabled, animated: false)
    }

    @discardableResult
    func recalculatePreferredSize() -> NSSize {
        guard isViewLoaded else {
            return NSSize(width: popoverWidth, height: 420)
        }
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        let contentHeight = ceil(rootStack.fittingSize.height + 24)
        let target = NSSize(width: popoverWidth, height: max(220, contentHeight))
        if abs(preferredContentSize.width - target.width) > 0.5 || abs(preferredContentSize.height - target.height) > 0.5 {
            preferredContentSize = target
            if let onPreferredSizeChanged {
                onPreferredSizeChanged(target)
            } else {
                view.setFrameSize(target)
            }
            view.layoutSubtreeIfNeeded()
        }

        let details = activeContentVC?.layoutDiagnosticsSummary ?? "none"
        let sig = String(
            format: "%.0fx%.0f|provider=%@|count=%d|%@",
            target.width,
            target.height,
            registry.selectedProviderID,
            registry.orderedProviders.count,
            details
        )
        if sig != lastLoggedLayoutSignature {
            lastLoggedLayoutSignature = sig
            AppLogger.shared.info(
                "Popover layout fitted: size=\(Int(target.width))x\(Int(target.height))pt (provider=\(registry.selectedProviderID), groups=\(registry.orderedProviders.count), \(details))"
            )
        }
        return target
    }

    private func setupLayout() {
        let visual = NSVisualEffectView()
        visual.translatesAutoresizingMaskIntoConstraints = false
        visual.material = .hudWindow
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.appearance = NSAppearance(named: .darkAqua)
        visual.wantsLayer = true
        visual.layer?.cornerRadius = PopoverCanvasView.cornerRadius
        visual.layer?.masksToBounds = true
        visual.maskImage = Self.makeRoundedMaskImage(cornerRadius: PopoverCanvasView.cornerRadius)
        view.addSubview(visual)

        let tintHost = DeepPurpleBackdropView()
        tintHost.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tintHost)

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 9
        rootStack.detachesHiddenViews = true
        rootStack.setHuggingPriority(.required, for: .vertical)
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        let borderOverlay = PopoverBorderOverlayView()
        borderOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(borderOverlay)

        let bottomPin = rootStack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -12)
        bottomPin.priority = .defaultHigh

        NSLayoutConstraint.activate([
            visual.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            visual.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            visual.topAnchor.constraint(equalTo: view.topAnchor),
            visual.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            tintHost.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tintHost.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tintHost.topAnchor.constraint(equalTo: view.topAnchor),
            tintHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            bottomPin,
            rootStack.widthAnchor.constraint(equalToConstant: 328),

            borderOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            borderOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            borderOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            borderOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        // 1. NeonBar Brand Header
        let header = buildHeader()
        rootStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // Top Divider
        let topDiv = makeDivider()
        rootStack.addArrangedSubview(topDiv)
        topDiv.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 2. Provider Group Switch Bar (with horizontal drag reordering)
        groupBar.onSelectProvider = { [weak self] id in
            self?.registry.selectProvider(id: id)
        }
        groupBar.onMoveProvider = { [weak self] fromIdx, toIdx in
            self?.registry.moveProvider(fromIndex: fromIdx, toIndex: toIdx)
        }
        rootStack.addArrangedSubview(groupBar)
        groupBar.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 3. Active Provider Dedicated Content Host
        contentHost.translatesAutoresizingMaskIntoConstraints = false
        contentHost.setContentHuggingPriority(.required, for: .vertical)
        rootStack.addArrangedSubview(contentHost)
        contentHost.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        // 4. Footer Divider + Common Footer
        let botDiv = makeDivider()
        rootStack.addArrangedSubview(botDiv)
        botDiv.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let footer = buildFooter()
        rootStack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func mountContentIfNeeded(for provider: any UsageProvider) {
        let targetVC: any ProviderContentViewController
        if let existing = contentVCs[provider.id] {
            targetVC = existing
        } else {
            let created = provider.makeContentViewController()
            created.onPreferredSizeChanged = { [weak self] in
                self?.recalculatePreferredSize()
            }
            contentVCs[provider.id] = created
            targetVC = created
        }

        if activeContentVC === targetVC {
            return
        }

        if let current = activeContentVC {
            current.view.removeFromSuperview()
            current.removeFromParent()
        }

        addChild(targetVC)
        let childView = targetVC.view
        childView.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(childView)
        NSLayoutConstraint.activate([
            childView.leadingAnchor.constraint(equalTo: contentHost.leadingAnchor),
            childView.trailingAnchor.constraint(equalTo: contentHost.trailingAnchor),
            childView.topAnchor.constraint(equalTo: contentHost.topAnchor),
            childView.bottomAnchor.constraint(equalTo: contentHost.bottomAnchor)
        ])
        activeContentVC = targetVC
    }

    private func buildHeader() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let logo = NSImageView(image: IconStore.shared.appBrandIcon(size: NSSize(width: 28, height: 28)))
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.imageScaling = .scaleProportionallyUpOrDown

        let title = NSTextField(labelWithString: "NeonBar")
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)
        title.textColor = Theme.textPrimary

        let subtitle = NSTextField(labelWithString: "AI 用量监控条")
        subtitle.translatesAutoresizingMaskIntoConstraints = false
        subtitle.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        subtitle.textColor = Theme.textMuted

        refreshButton.onTap = { [weak self] in
            self?.onRequestRefresh?()
        }

        container.addSubview(logo)
        container.addSubview(title)
        container.addSubview(subtitle)
        container.addSubview(refreshButton)

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 34),

            logo.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            logo.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            logo.widthAnchor.constraint(equalToConstant: 28),
            logo.heightAnchor.constraint(equalToConstant: 28),

            title.leadingAnchor.constraint(equalTo: logo.trailingAnchor, constant: 9),
            title.topAnchor.constraint(equalTo: container.topAnchor, constant: 1),

            subtitle.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            subtitle.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -1),

            refreshButton.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            refreshButton.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        return container
    }

    private func buildFooter() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.setHuggingPriority(.required, for: .vertical)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let metaRow = NSView()
        metaRow.translatesAutoresizingMaskIntoConstraints = false

        updatedLabel.translatesAutoresizingMaskIntoConstraints = false
        updatedLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        updatedLabel.textColor = Theme.textMuted

        nextRefreshLabel.translatesAutoresizingMaskIntoConstraints = false
        nextRefreshLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        nextRefreshLabel.textColor = Theme.textMuted

        metaRow.addSubview(updatedLabel)
        metaRow.addSubview(nextRefreshLabel)
        NSLayoutConstraint.activate([
            metaRow.heightAnchor.constraint(equalToConstant: 15),
            updatedLabel.leadingAnchor.constraint(equalTo: metaRow.leadingAnchor),
            updatedLabel.centerYAnchor.constraint(equalTo: metaRow.centerYAnchor),
            nextRefreshLabel.trailingAnchor.constraint(equalTo: metaRow.trailingAnchor),
            nextRefreshLabel.centerYAnchor.constraint(equalTo: metaRow.centerYAnchor)
        ])

        let intervalRow = NSView()
        intervalRow.translatesAutoresizingMaskIntoConstraints = false

        let slidersIcon = NSImageView(
            image: IconStore.shared.svg(named: "sliders-horizontal", hexColor: "#E879F9", pointSize: 12)
        )
        slidersIcon.translatesAutoresizingMaskIntoConstraints = false

        intervalPopup.translatesAutoresizingMaskIntoConstraints = false
        intervalPopup.controlSize = .small
        intervalPopup.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        intervalPopup.removeAllItems()
        for option in RefreshInterval.allCases {
            intervalPopup.addItem(withTitle: option.displayTitle)
        }
        intervalPopup.target = self
        intervalPopup.action = #selector(handleIntervalChange)

        intervalRow.addSubview(slidersIcon)
        intervalRow.addSubview(intervalPopup)
        NSLayoutConstraint.activate([
            intervalRow.heightAnchor.constraint(equalToConstant: 24),
            slidersIcon.leadingAnchor.constraint(equalTo: intervalRow.leadingAnchor),
            slidersIcon.centerYAnchor.constraint(equalTo: intervalRow.centerYAnchor),
            slidersIcon.widthAnchor.constraint(equalToConstant: 12),
            slidersIcon.heightAnchor.constraint(equalToConstant: 12),

            intervalPopup.leadingAnchor.constraint(equalTo: slidersIcon.trailingAnchor, constant: 7),
            intervalPopup.trailingAnchor.constraint(equalTo: intervalRow.trailingAnchor),
            intervalPopup.centerYAnchor.constraint(equalTo: intervalRow.centerYAnchor)
        ])

        let bottomRow = NSView()
        bottomRow.translatesAutoresizingMaskIntoConstraints = false

        let launchLabel = NSTextField(labelWithString: "开机自启")
        launchLabel.translatesAutoresizingMaskIntoConstraints = false
        launchLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        launchLabel.textColor = Theme.textSecondary

        launchSwitch.onToggle = { [weak self] enabled in
            self?.onToggleLaunchAtLogin?(enabled)
        }

        quitButton.onTap = { [weak self] in
            self?.onRequestQuit?()
        }

        bottomRow.addSubview(launchLabel)
        bottomRow.addSubview(launchSwitch)
        bottomRow.addSubview(quitButton)

        NSLayoutConstraint.activate([
            bottomRow.heightAnchor.constraint(equalToConstant: 22),

            launchLabel.leadingAnchor.constraint(equalTo: bottomRow.leadingAnchor),
            launchLabel.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),

            launchSwitch.leadingAnchor.constraint(equalTo: launchLabel.trailingAnchor, constant: 8),
            launchSwitch.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),

            quitButton.trailingAnchor.constraint(equalTo: bottomRow.trailingAnchor),
            quitButton.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor)
        ])

        stack.addArrangedSubview(metaRow)
        stack.addArrangedSubview(intervalRow)
        stack.addArrangedSubview(bottomRow)
        metaRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        intervalRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        bottomRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        return stack
    }

    private func makeDivider() -> NSView {
        let div = NSView()
        div.translatesAutoresizingMaskIntoConstraints = false
        div.wantsLayer = true
        div.layer?.backgroundColor = Theme.divider.cgColor
        div.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return div
    }

    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 2
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }

    @objc private func handleIntervalChange() {
        let idx = intervalPopup.indexOfSelectedItem
        guard idx >= 0 && idx < RefreshInterval.allCases.count else { return }
        let selected = RefreshInterval.allCases[idx]
        nextRefreshLabel.stringValue = selected.shortStatus
        onChangeInterval?(selected)
    }
}

// MARK: - Popover Subviews

private final class PopoverCanvasView: NSView {
    static let cornerRadius: CGFloat = 15

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

private final class PopoverBorderOverlayView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = PopoverCanvasView.cornerRadius
        layer?.borderWidth = 1
        layer?.borderColor = Theme.popoverBorder.cgColor
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private final class DeepPurpleBackdropView: NSView {
    private let baseGrad = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = PopoverCanvasView.cornerRadius
        layer?.masksToBounds = true
        baseGrad.startPoint = CGPoint(x: 0.2, y: 1.0)
        baseGrad.endPoint = CGPoint(x: 0.8, y: 0.0)
        baseGrad.colors = [Theme.popoverTop.cgColor, Theme.popoverBottom.cgColor]
        layer?.addSublayer(baseGrad)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        baseGrad.frame = bounds
        CATransaction.commit()
    }
}

@MainActor
private final class PopoverRefreshButton: NSView {
    var onTap: (() -> Void)?

    private let bgGrad = CAGradientLayer()
    private let iconView = RotatingIconView(
        image: IconStore.shared.svg(named: "refresh-cw", hexColor: "#FDF4FF", pointSize: 12),
        size: 12
    )
    private let titleLabel = NSTextField(labelWithString: "立即刷新")
    private var isRefreshing = false
    private var isHovered = false
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = Theme.refreshBorder.cgColor
        layer?.masksToBounds = true

        bgGrad.startPoint = CGPoint(x: 0, y: 1)
        bgGrad.endPoint = CGPoint(x: 1, y: 0)
        bgGrad.colors = [Theme.refreshGradStart.cgColor, Theme.refreshGradEnd.cgColor]
        layer?.addSublayer(bgGrad)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = Theme.color(0xFDF4FF)

        addSubview(iconView)
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 26),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleClick)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateAppearance()
    }

    @objc private func handleClick() {
        guard !isRefreshing else { return }
        onTap?()
    }

    override func layout() {
        super.layout()
        bgGrad.frame = bounds
    }

    func setRefreshing(_ refreshing: Bool) {
        isRefreshing = refreshing
        titleLabel.stringValue = refreshing ? "获取中…" : "立即刷新"
        iconView.setSpinning(refreshing)
        updateAppearance()
    }

    private func updateAppearance() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.14)
        if isHovered && !isRefreshing {
            bgGrad.colors = [Theme.refreshHoverStart.cgColor, Theme.refreshHoverEnd.cgColor]
        } else {
            bgGrad.colors = [Theme.refreshGradStart.cgColor, Theme.refreshGradEnd.cgColor]
        }
        CATransaction.commit()
        alphaValue = isRefreshing ? 0.78 : 1.0
    }
}

@MainActor
private final class PopoverQuitButton: NSView {
    var onTap: (() -> Void)?

    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "退出")
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.clear.cgColor

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = IconStore.shared.svg(named: "power", hexColor: "#C4B5FD", pointSize: 12)

        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        label.textColor = Theme.textMuted

        addSubview(iconView)
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),

            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleClick)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.backgroundColor = Theme.color(0xFB7185, alpha: 0.14).cgColor
        iconView.image = IconStore.shared.svg(named: "power", hexColor: "#FB7185", pointSize: 12)
        label.textColor = Theme.textDanger
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
        iconView.image = IconStore.shared.svg(named: "power", hexColor: "#C4B5FD", pointSize: 12)
        label.textColor = Theme.textMuted
    }

    @objc private func handleClick() {
        onTap?()
    }
}
