import AppKit

/// Pure coordinate calculator for positioning and top-anchoring the borderless floating menu panel
/// in macOS global screen coordinates (origin at bottom-left, Y increasing upward).
enum FloatingPanelPositioner {
    static let defaultTopGap: CGFloat = 6
    static let defaultHorizontalMargin: CGFloat = 8

    static func panelFrame(
        anchorRect: NSRect,
        panelSize: NSSize,
        visibleFrame: NSRect,
        topGap: CGFloat = defaultTopGap,
        horizontalMargin: CGFloat = defaultHorizontalMargin
    ) -> NSRect {
        let idealX = round(anchorRect.midX - panelSize.width / 2.0)
        let originX = clampedHorizontalOrigin(
            idealX: idealX,
            panelWidth: panelSize.width,
            visibleFrame: visibleFrame,
            horizontalMargin: horizontalMargin
        )
        let topY = anchorRect.minY - topGap
        let originY = topY - panelSize.height
        return NSRect(x: originX, y: originY, width: panelSize.width, height: panelSize.height)
    }

    static func resizedFrame(
        anchoringTopOf currentFrame: NSRect,
        toSize newSize: NSSize,
        within visibleFrame: NSRect? = nil,
        horizontalMargin: CGFloat = defaultHorizontalMargin
    ) -> NSRect {
        let oldMaxY = currentFrame.maxY
        let originY = oldMaxY - newSize.height

        let idealX: CGFloat
        if abs(currentFrame.width - newSize.width) < 0.5 {
            idealX = currentFrame.origin.x
        } else {
            idealX = round(currentFrame.midX - newSize.width / 2.0)
        }

        let originX: CGFloat
        if let visibleFrame {
            originX = clampedHorizontalOrigin(
                idealX: idealX,
                panelWidth: newSize.width,
                visibleFrame: visibleFrame,
                horizontalMargin: horizontalMargin
            )
        } else {
            originX = idealX
        }

        return NSRect(x: originX, y: originY, width: newSize.width, height: newSize.height)
    }

    private static func clampedHorizontalOrigin(
        idealX: CGFloat,
        panelWidth: CGFloat,
        visibleFrame: NSRect,
        horizontalMargin: CGFloat
    ) -> CGFloat {
        let minX = visibleFrame.minX + horizontalMargin
        let maxX = visibleFrame.maxX - horizontalMargin - panelWidth
        if maxX >= minX {
            return min(max(idealX, minX), maxX)
        }
        return round(visibleFrame.minX + (visibleFrame.width - panelWidth) / 2.0)
    }
}

/// Borderless, transparent, non-activating floating panel that replaces macOS NSPopover
/// to eliminate system popover chrome/cap artifacts while keeping Escape dismiss and popup menu support.
@MainActor
final class FloatingMenuPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.keyCode == 53 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            onEscape?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
