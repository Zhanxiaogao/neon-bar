import AppKit
import QuartzCore

public struct ProviderTabDescriptor: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let productIconName: String

    public init(id: String, displayName: String, productIconName: String) {
        self.id = id
        self.displayName = displayName
        self.productIconName = productIconName
    }
}

@MainActor
final class ProviderGroupBar: NSView {
    var onSelectProvider: ((String) -> Void)?
    var onMoveProvider: ((Int, Int) -> Void)?

    private let barHeight: CGFloat = 34
    private let inset: CGFloat = 3
    private let spacing: CGFloat = 4
    private let dragThreshold: CGFloat = 5

    private var items: [ProviderTabDescriptor] = []
    private var selectedID: String = ""
    private var pillViews: [ProviderTabPillView] = []
    private let dropSlotIndicator = CALayer()

    // Drag state
    private var pressedIndex: Int?
    private var dragStartPoint: NSPoint = .zero
    private var dragOriginFrame: NSRect = .zero
    private var isDragging: Bool = false
    private var hoverTargetIndex: Int?

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: barHeight)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.backgroundColor = Theme.groupTrackBackground.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = Theme.groupTrackBorder.cgColor
        layer?.masksToBounds = false
        setContentHuggingPriority(.required, for: .vertical)

        toolTip = "拖拽可调整分组顺序，首位分组将显示在 Touch Bar"

        dropSlotIndicator.cornerRadius = 7.5
        dropSlotIndicator.backgroundColor = Theme.groupDropSlotBackground.cgColor
        dropSlotIndicator.borderWidth = 1
        dropSlotIndicator.borderColor = Theme.groupDropSlotBorder.cgColor
        dropSlotIndicator.isHidden = true
        layer?.addSublayer(dropSlotIndicator)

        heightAnchor.constraint(equalToConstant: barHeight).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(providers: [ProviderTabDescriptor], selectedID: String) {
        self.items = providers
        self.selectedID = selectedID
        rebuildPills()
    }

    private func rebuildPills() {
        pillViews.forEach { $0.removeFromSuperview() }
        pillViews.removeAll()

        let isSingle = items.count <= 1
        for (idx, item) in items.enumerated() {
            let pill = ProviderTabPillView(
                descriptor: item,
                isSelected: item.id == selectedID,
                isPrimary: idx == 0,
                isSingle: isSingle
            )
            pill.toolTip = toolTip
            addSubview(pill)
            pillViews.append(pill)
        }

        dropSlotIndicator.isHidden = true
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        guard !isDragging else { return }
        let frames = Self.slotFrames(count: pillViews.count, in: bounds, inset: inset, spacing: spacing)
        for (idx, pill) in pillViews.enumerated() where idx < frames.count {
            pill.frame = frames[idx]
        }
    }

    // MARK: - Pure Slot & Drag Target Geometry (Unit-Testable)

    static func slotFrames(count: Int, in bounds: CGRect, inset: CGFloat = 3, spacing: CGFloat = 4) -> [CGRect] {
        guard count > 0 else { return [] }
        let innerW = max(0, bounds.width - inset * 2)
        let innerH = max(0, bounds.height - inset * 2)
        let totalSpacing = spacing * CGFloat(max(0, count - 1))
        let itemW = (innerW - totalSpacing) / CGFloat(count)
        return (0..<count).map { idx in
            let x = inset + CGFloat(idx) * (itemW + spacing)
            return CGRect(x: x, y: inset, width: itemW, height: innerH)
        }
    }

    static func targetIndex(forDragCenterX centerX: CGFloat, slotFrames: [CGRect]) -> Int {
        guard !slotFrames.isEmpty else { return 0 }
        var bestIndex = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (idx, rect) in slotFrames.enumerated() {
            let dist = abs(centerX - rect.midX)
            if dist < bestDistance {
                bestDistance = dist
                bestIndex = idx
            }
        }
        return bestIndex
    }

    // MARK: - Mouse Click & Horizontal Drag Reordering

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let idx = pillViews.firstIndex(where: { $0.frame.contains(point) }) else {
            pressedIndex = nil
            return
        }
        pressedIndex = idx
        dragStartPoint = point
        dragOriginFrame = pillViews[idx].frame
        isDragging = false
        hoverTargetIndex = idx
    }

    override func mouseDragged(with event: NSEvent) {
        guard let sourceIdx = pressedIndex, sourceIdx < pillViews.count else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - dragStartPoint.x

        if !isDragging {
            guard abs(dx) >= dragThreshold else { return }
            isDragging = true
            let draggedPill = pillViews[sourceIdx]
            draggedPill.setDraggingStyle(true)
            draggedPill.layer?.zPosition = 100
        }

        let draggedPill = pillViews[sourceIdx]

        // Single provider: gentle damped rubber-band feedback, completely safe no-op on release
        if pillViews.count <= 1 {
            let damped = max(-4, min(4, dx * 0.14))
            var frame = dragOriginFrame
            frame.origin.x = dragOriginFrame.origin.x + damped
            draggedPill.frame = frame
            return
        }

        let minX = inset
        let maxX = max(inset, bounds.width - inset - dragOriginFrame.width)
        var newFrame = dragOriginFrame
        newFrame.origin.x = max(minX, min(maxX, dragOriginFrame.origin.x + dx))
        draggedPill.frame = newFrame

        let slots = Self.slotFrames(count: pillViews.count, in: bounds, inset: inset, spacing: spacing)
        let targetIdx = Self.targetIndex(forDragCenterX: newFrame.midX, slotFrames: slots)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropSlotIndicator.isHidden = false
        dropSlotIndicator.frame = slots[targetIdx]
        CATransaction.commit()

        if hoverTargetIndex != targetIdx {
            hoverTargetIndex = targetIdx
            animateDisplacedPills(sourceIndex: sourceIdx, targetIndex: targetIdx, slots: slots)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let sourceIdx = pressedIndex, sourceIdx < pillViews.count else {
            resetDragState()
            return
        }

        let point = convert(event.locationInWindow, from: nil)
        let wasDragging = isDragging
        let finalTarget = hoverTargetIndex ?? sourceIdx
        let draggedPill = pillViews[sourceIdx]

        if !wasDragging {
            resetDragState()
            if draggedPill.frame.contains(point), sourceIdx < items.count {
                onSelectProvider?(items[sourceIdx].id)
            }
            return
        }

        let slots = Self.slotFrames(count: pillViews.count, in: bounds, inset: inset, spacing: spacing)
        let destinationFrame = finalTarget < slots.count ? slots[finalTarget] : dragOriginFrame

        dropSlotIndicator.isHidden = true
        draggedPill.setDraggingStyle(false)
        draggedPill.layer?.zPosition = 0

        let shouldCommitMove = items.count > 1 && finalTarget != sourceIdx
        resetDragState()

        if shouldCommitMove {
            onMoveProvider?(sourceIdx, finalTarget)
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                draggedPill.animator().frame = destinationFrame
            }
        }
    }

    private func animateDisplacedPills(sourceIndex: Int, targetIndex: Int, slots: [CGRect]) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            for (idx, pill) in pillViews.enumerated() where idx != sourceIndex {
                let visualSlot: Int
                if sourceIndex < targetIndex {
                    visualSlot = (idx > sourceIndex && idx <= targetIndex) ? idx - 1 : idx
                } else if sourceIndex > targetIndex {
                    visualSlot = (idx >= targetIndex && idx < sourceIndex) ? idx + 1 : idx
                } else {
                    visualSlot = idx
                }
                if visualSlot >= 0 && visualSlot < slots.count {
                    pill.animator().frame = slots[visualSlot]
                }
            }
        }
    }

    private func resetDragState() {
        pressedIndex = nil
        isDragging = false
        hoverTargetIndex = nil
        dropSlotIndicator.isHidden = true
    }
}

@MainActor
private final class ProviderTabPillView: NSView {
    private let bgGrad = CAGradientLayer()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let contentStack = NSStackView()

    private let isSelected: Bool
    private let isSingle: Bool
    private var isHovered: Bool = false
    private var isDraggingVisual: Bool = false
    private var tracking: NSTrackingArea?

    init(descriptor: ProviderTabDescriptor, isSelected: Bool, isPrimary: Bool, isSingle: Bool) {
        self.isSelected = isSelected
        self.isSingle = isSingle
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7.5
        layer?.borderWidth = 1
        layer?.masksToBounds = false

        bgGrad.cornerRadius = 7.5
        bgGrad.startPoint = CGPoint(x: 0, y: 1)
        bgGrad.endPoint = CGPoint(x: 1, y: 0)
        bgGrad.colors = [Theme.groupActiveStart.cgColor, Theme.groupActiveEnd.cgColor]
        layer?.addSublayer(bgGrad)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = IconStore.shared.productIcon(
            named: descriptor.productIconName,
            size: NSSize(width: 14, height: 14)
        )
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.stringValue = descriptor.displayName
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail

        contentStack.orientation = .horizontal
        contentStack.alignment = .centerY
        contentStack.spacing = 6
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(titleLabel)
        addSubview(contentStack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 14),
            iconView.heightAnchor.constraint(equalToConstant: 14),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8)
        ])

        if isSingle {
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10).isActive = true
        } else {
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor).isActive = true
        }

        _ = isPrimary
        applyVisualState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // Forward mouse events to parent ProviderGroupBar so click & drag work seamlessly anywhere on the pill
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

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
        applyVisualState()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyVisualState()
    }

    func setDraggingStyle(_ dragging: Bool) {
        isDraggingVisual = dragging
        applyVisualState()
    }

    private func applyVisualState() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isDraggingVisual {
            bgGrad.isHidden = false
            layer?.backgroundColor = Theme.color(0x2D1847, alpha: 0.96).cgColor
            layer?.borderColor = Theme.color(0xF472B6, alpha: 0.78).cgColor
            layer?.shadowColor = Theme.color(0xEC4899, alpha: 0.55).cgColor
            layer?.shadowRadius = 7
            layer?.shadowOpacity = 0.65
            layer?.shadowOffset = CGSize(width: 0, height: -2)
            titleLabel.textColor = Theme.textPureWhite
        } else if isSelected {
            bgGrad.isHidden = false
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = Theme.groupActiveBorder.cgColor
            layer?.shadowColor = Theme.color(0xC048D2, alpha: 0.35).cgColor
            layer?.shadowRadius = 4
            layer?.shadowOpacity = 0.35
            layer?.shadowOffset = CGSize(width: 0, height: -1)
            titleLabel.textColor = Theme.textPureWhite
        } else {
            bgGrad.isHidden = true
            layer?.backgroundColor = isHovered ? Theme.groupHoverBackground.cgColor : NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            layer?.shadowOpacity = 0
            titleLabel.textColor = isHovered ? Theme.textPrimary : Theme.textMuted
        }
        CATransaction.commit()
    }
}
