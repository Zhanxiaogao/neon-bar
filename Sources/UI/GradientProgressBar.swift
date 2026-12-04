import AppKit
import QuartzCore

final class GradientProgressBar: NSView {
    private let trackLayer = CALayer()
    private let fillLayer = CAGradientLayer()

    private var currentFraction: CGFloat = 0
    private var cornerRadiusValue: CGFloat

    init(height: CGFloat, cornerRadius: CGFloat? = nil) {
        self.cornerRadiusValue = cornerRadius ?? (height / 2.0)
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: height))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.masksToBounds = false

        trackLayer.backgroundColor = Theme.progressTrack.cgColor
        trackLayer.cornerRadius = self.cornerRadiusValue
        trackLayer.masksToBounds = true
        layer?.addSublayer(trackLayer)

        fillLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fillLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fillLayer.cornerRadius = self.cornerRadiusValue
        fillLayer.shadowOffset = .zero
        fillLayer.shadowRadius = 4.0
        fillLayer.shadowOpacity = 0.50
        trackLayer.addSublayer(fillLayer)

        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(percent: Double, colors: [CGColor], glowColor: CGColor) {
        currentFraction = CGFloat(max(0.0, min(100.0, percent)) / 100.0)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        fillLayer.colors = colors
        fillLayer.shadowColor = glowColor
        layoutSublayers()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        layoutSublayers()
    }

    private func layoutSublayers() {
        trackLayer.frame = bounds
        let fillWidth: CGFloat
        if currentFraction <= 0.0001 {
            fillWidth = 0
        } else {
            fillWidth = max(cornerRadiusValue * 1.6, bounds.width * currentFraction)
        }
        fillLayer.frame = CGRect(x: 0, y: 0, width: min(bounds.width, fillWidth), height: bounds.height)
    }
}

final class RotatingIconView: NSView {
    private let iconLayer = CALayer()
    private let spinKey = "com.yuyu.neonbar.iconSpin"
    private var isSpinning = false

    init(image: NSImage, size: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contentsScale = 2.0
        iconLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer?.addSublayer(iconLayer)

        setImage(image)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: size),
            heightAnchor.constraint(equalToConstant: size)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setImage(_ image: NSImage) {
        var rect = NSRect(origin: .zero, size: image.size)
        iconLayer.contents = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func setSpinning(_ spinning: Bool) {
        guard isSpinning != spinning else { return }
        isSpinning = spinning
        if spinning {
            let anim = CABasicAnimation(keyPath: "transform.rotation.z")
            anim.fromValue = 0
            anim.toValue = -CGFloat.pi * 2.0
            anim.duration = 0.85
            anim.repeatCount = .infinity
            anim.isRemovedOnCompletion = false
            iconLayer.add(anim, forKey: spinKey)
        } else {
            iconLayer.removeAnimation(forKey: spinKey)
            iconLayer.transform = CATransform3DIdentity
        }
    }
}

@MainActor
final class PopoverQuotaRow: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "--%")
    private let resetLabel = NSTextField(labelWithString: "")
    private let progressBar = GradientProgressBar(height: 7, cornerRadius: 3.5)

    init(iconName: String, title: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = IconStore.shared.svg(named: iconName, hexColor: "#C084FC", pointSize: 11.5)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        titleLabel.textColor = Theme.textSecondary

        percentLabel.translatesAutoresizingMaskIntoConstraints = false
        percentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
        percentLabel.textColor = Theme.textPureWhite

        resetLabel.translatesAutoresizingMaskIntoConstraints = false
        resetLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        resetLabel.textColor = Theme.textMuted
        resetLabel.alignment = .right
        resetLabel.isHidden = true

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(percentLabel)
        addSubview(resetLabel)
        addSubview(progressBar)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor),
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            iconView.widthAnchor.constraint(equalToConstant: 12),
            iconView.heightAnchor.constraint(equalToConstant: 12),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
            titleLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            percentLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 5),
            percentLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            resetLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            resetLabel.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            progressBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            progressBar.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 5),
            progressBar.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(percent: Double?, countdown: String?, colors: [CGColor], glow: CGColor) {
        percentLabel.textColor = Theme.textPureWhite
        percentLabel.stringValue = UsageFormatter.formatPercent(percent, decimals: 2)
        if let trimmed = countdown?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            resetLabel.stringValue = trimmed
            resetLabel.isHidden = false
        } else {
            resetLabel.stringValue = ""
            resetLabel.isHidden = true
        }
        progressBar.alphaValue = 1.0
        progressBar.update(percent: percent ?? 0, colors: colors, glowColor: glow)
    }

    func updateDisabled(statusText: String, reasonText: String) {
        percentLabel.textColor = Theme.textMuted
        percentLabel.stringValue = statusText
        resetLabel.stringValue = reasonText
        resetLabel.isHidden = reasonText.isEmpty
        progressBar.alphaValue = 0.55
        progressBar.update(percent: 0, colors: Theme.weeklyGradient, glowColor: NSColor.clear.cgColor)
    }

    var displayedResetText: String {
        resetLabel.isHidden ? "" : resetLabel.stringValue
    }

    var isResetLabelHidden: Bool {
        resetLabel.isHidden
    }
}

@MainActor
enum PopoverCardFactory {
    static func makeSectionCard(
        iconName: String,
        title: String,
        rows: [PopoverQuotaRow]
    ) -> NSView {
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.cornerRadius = 11
        card.layer?.backgroundColor = Theme.cardBackground.cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = Theme.cardBorder.cgColor
        card.setContentHuggingPriority(.required, for: .vertical)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.detachesHiddenViews = true
        stack.setHuggingPriority(.required, for: .vertical)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        let head = NSView()
        head.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView(image: IconStore.shared.svg(named: iconName, hexColor: "#F472B6", pointSize: 13))
        icon.translatesAutoresizingMaskIntoConstraints = false

        let titleField = NSTextField(labelWithString: title)
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleField.textColor = Theme.textPrimary

        head.addSubview(icon)
        head.addSubview(titleField)

        NSLayoutConstraint.activate([
            head.heightAnchor.constraint(equalToConstant: 17),
            icon.leadingAnchor.constraint(equalTo: head.leadingAnchor),
            icon.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 13),
            icon.heightAnchor.constraint(equalToConstant: 13),

            titleField.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            titleField.trailingAnchor.constraint(lessThanOrEqualTo: head.trailingAnchor),
            titleField.centerYAnchor.constraint(equalTo: head.centerYAnchor)
        ])

        stack.addArrangedSubview(head)
        head.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        for row in rows {
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 11),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -11),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10)
        ])

        return card
    }
}
