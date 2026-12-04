import AppKit
import QuartzCore

@MainActor
final class NeonSwitch: NSControl {
    var onToggle: ((Bool) -> Void)?

    private(set) var isOn: Bool = false

    private let trackWidth: CGFloat = 36
    private let trackHeight: CGFloat = 20
    private let thumbDiameter: CGFloat = 14
    private let thumbInset: CGFloat = 3

    private let offTrackLayer = CALayer()
    private let onGradientLayer = CAGradientLayer()
    private let borderLayer = CALayer()
    private let thumbLayer = CALayer()

    private var isHovered = false
    private var isPressed = false
    private var trackingArea: NSTrackingArea?

    override var intrinsicContentSize: NSSize {
        NSSize(width: trackWidth, height: trackHeight)
    }

    override var acceptsFirstResponder: Bool { true }

    init(isOn: Bool = false, accessibilityLabel: String = "开关") {
        self.isOn = isOn
        super.init(frame: NSRect(x: 0, y: 0, width: trackWidth, height: trackHeight))
        setupLayers()
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        setAccessibilityLabel(accessibilityLabel)
        setAccessibilityValue(isOn ? 1 : 0)
        applyVisualState(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupLayers() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.masksToBounds = false

        let radius = trackHeight / 2.0

        offTrackLayer.cornerRadius = radius
        offTrackLayer.masksToBounds = true
        layer?.addSublayer(offTrackLayer)

        onGradientLayer.cornerRadius = radius
        onGradientLayer.masksToBounds = true
        onGradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        onGradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        onGradientLayer.colors = [
            Theme.color(0xEC4899).cgColor,
            Theme.color(0xA855F7).cgColor
        ]
        layer?.addSublayer(onGradientLayer)

        borderLayer.cornerRadius = radius
        borderLayer.borderWidth = 1.0
        borderLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(borderLayer)

        thumbLayer.cornerRadius = thumbDiameter / 2.0
        thumbLayer.shadowColor = NSColor.black.cgColor
        thumbLayer.shadowOpacity = 0.35
        thumbLayer.shadowRadius = 2.2
        thumbLayer.shadowOffset = CGSize(width: 0, height: -1)
        layer?.addSublayer(thumbLayer)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: trackWidth),
            heightAnchor.constraint(equalToConstant: trackHeight)
        ])
    }

    func setOn(_ on: Bool, animated: Bool = true) {
        guard isOn != on else {
            applyVisualState(animated: false)
            return
        }
        isOn = on
        setAccessibilityValue(isOn ? 1 : 0)
        applyVisualState(animated: animated)
    }

    override func layout() {
        super.layout()
        applyVisualState(animated: false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyVisualState(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        applyVisualState(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        isPressed = true
        applyVisualState(animated: true)
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let location = convert(event.locationInWindow, from: nil)
        let shouldToggle = isPressed && bounds.insetBy(dx: -4, dy: -4).contains(location)
        isPressed = false
        if shouldToggle {
            toggleAndNotify()
        } else {
            applyVisualState(animated: true)
        }
    }

    override func keyDown(with event: NSEvent) {
        // Space (49) or Return (36) or Enter (76)
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 {
            toggleAndNotify()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        toggleAndNotify()
        return true
    }

    private func toggleAndNotify() {
        setOn(!isOn, animated: true)
        onToggle?(isOn)
        if let action = action {
            sendAction(action, to: target)
        }
    }

    private func applyVisualState(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(animated ? 0.18 : 0.0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))

        let trackRect = CGRect(x: 0, y: 0, width: trackWidth, height: trackHeight)
        offTrackLayer.frame = trackRect
        onGradientLayer.frame = trackRect
        borderLayer.frame = trackRect

        offTrackLayer.backgroundColor = isHovered
            ? Theme.color(0x3B2B52, alpha: 0.96).cgColor
            : Theme.color(0x2B1E3D, alpha: 0.96).cgColor

        onGradientLayer.colors = isHovered
            ? [Theme.color(0xF472B6).cgColor, Theme.color(0xC084FC).cgColor]
            : [Theme.color(0xEC4899).cgColor, Theme.color(0xA855F7).cgColor]
        onGradientLayer.opacity = isOn ? 1.0 : 0.0

        if isOn {
            borderLayer.borderColor = Theme.color(0xF472B6, alpha: isHovered ? 0.85 : 0.68).cgColor
            layer?.shadowColor = Theme.color(0xEC4899, alpha: 0.55).cgColor
            layer?.shadowRadius = isHovered ? 6.0 : 4.0
            layer?.shadowOpacity = 0.45
            layer?.shadowOffset = .zero
        } else {
            borderLayer.borderColor = Theme.color(0xD8B4FE, alpha: isHovered ? 0.42 : 0.26).cgColor
            layer?.shadowOpacity = 0.0
        }

        let stretch: CGFloat = isPressed ? 2.0 : 0.0
        let thumbW = thumbDiameter + stretch
        let thumbX: CGFloat
        if isOn {
            thumbX = trackWidth - thumbInset - thumbW
        } else {
            thumbX = thumbInset
        }
        thumbLayer.frame = CGRect(
            x: thumbX,
            y: (trackHeight - thumbDiameter) / 2.0,
            width: thumbW,
            height: thumbDiameter
        )
        thumbLayer.backgroundColor = isOn
            ? NSColor.white.cgColor
            : Theme.color(0xE9D5FF, alpha: isHovered ? 0.96 : 0.88).cgColor

        CATransaction.commit()
    }
}
