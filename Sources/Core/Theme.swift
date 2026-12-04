import AppKit

enum Theme {
    static func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    // Popover deep-purple frosted surfaces (clean, no harsh spotlight glare)
    static let popoverTop = color(0x1D112C, alpha: 0.96)
    static let popoverBottom = color(0x140C20, alpha: 0.98)
    static let popoverBorder = color(0xD8B4FE, alpha: 0.24)

    static let cardBackground = color(0xFFFFFF, alpha: 0.048)
    static let cardBorder = color(0xD8B4FE, alpha: 0.16)
    static let divider = color(0xE879F9, alpha: 0.15)

    // Provider Group Bar
    static let groupTrackBackground = color(0xFFFFFF, alpha: 0.042)
    static let groupTrackBorder = color(0xD8B4FE, alpha: 0.14)
    static let groupActiveStart = color(0xEC4899, alpha: 0.24)
    static let groupActiveEnd = color(0xA855F7, alpha: 0.30)
    static let groupActiveBorder = color(0xF472B6, alpha: 0.44)
    static let groupHoverBackground = color(0xFFFFFF, alpha: 0.065)
    static let groupDropSlotBackground = color(0xC084FC, alpha: 0.16)
    static let groupDropSlotBorder = color(0xE879F9, alpha: 0.48)

    // Typography
    static let textPrimary = color(0xFAF5FF)
    static let textPureWhite = NSColor.white
    static let textSecondary = color(0xE9D5FF)
    static let textMuted = color(0xC4B5FD, alpha: 0.88)
    static let textSubtle = color(0xD8B4FE, alpha: 0.84)
    static let textDanger = color(0xFB7185)

    // Accent / Buttons
    static let badgeFill = color(0xFFFFFF, alpha: 0.07)
    static let badgeBorder = color(0xF472B6, alpha: 0.34)

    static let refreshGradStart = color(0xEC4899, alpha: 0.24)
    static let refreshGradEnd = color(0xA855F7, alpha: 0.30)
    static let refreshHoverStart = color(0xEC4899, alpha: 0.38)
    static let refreshHoverEnd = color(0xA855F7, alpha: 0.44)
    static let refreshBorder = color(0xE879F9, alpha: 0.42)

    static let progressTrack = color(0xFFFFFF, alpha: 0.10)

    // Touch Bar Pill Surfaces
    static func pillGradient(for tone: QuotaTone) -> [CGColor] {
        switch tone {
        case .normal:
            return [color(0x2B1538).cgColor, color(0x1C102A).cgColor, color(0x271333).cgColor]
        case .warn:
            return [color(0x35162B).cgColor, color(0x24101D).cgColor]
        case .danger:
            return [color(0x3F1024).cgColor, color(0x260A16).cgColor]
        }
    }

    static func pillBorderColor(for tone: QuotaTone) -> CGColor {
        switch tone {
        case .normal: return color(0xE879F9, alpha: 0.58).cgColor
        case .warn: return color(0xFB7185, alpha: 0.72).cgColor
        case .danger: return color(0xFF3B6B, alpha: 0.88).cgColor
        }
    }

    static func pillTextColor(for tone: QuotaTone) -> NSColor {
        switch tone {
        case .normal: return color(0xFDF4FF)
        case .warn, .danger: return color(0xFFE4E6)
        }
    }

    // Touch Bar Expanded Cards
    static let tbCardTop = color(0x261834, alpha: 0.94).cgColor
    static let tbCardBottom = color(0x180F22, alpha: 0.96).cgColor
    static let tbCardBorder = color(0xD8B4FE, alpha: 0.20).cgColor

    static let tbBrandStart = color(0xEC4899, alpha: 0.22).cgColor
    static let tbBrandEnd = color(0xA855F7, alpha: 0.28).cgColor
    static let tbBrandBorder = color(0xE879F9, alpha: 0.36).cgColor

    // Quota Gradients
    static func quotaGradient(for tone: QuotaTone) -> [CGColor] {
        switch tone {
        case .normal:
            return [color(0xF472B6).cgColor, color(0xC084FC).cgColor, color(0x818CF8).cgColor]
        case .warn:
            return [color(0xFB7185).cgColor, color(0xF472B6).cgColor, color(0xFBBF24).cgColor]
        case .danger:
            return [color(0xFF3B6B).cgColor, color(0xEC4899).cgColor]
        }
    }

    static func quotaGlow(for tone: QuotaTone) -> CGColor {
        switch tone {
        case .normal: return color(0xE879F9, alpha: 0.55).cgColor
        case .warn: return color(0xFB7185, alpha: 0.55).cgColor
        case .danger: return color(0xFF3B6B, alpha: 0.65).cgColor
        }
    }

    static let weeklyGradient: [CGColor] = [
        color(0xA855F7).cgColor,
        color(0xD946EF).cgColor,
        color(0xF0ABFC).cgColor
    ]

    static let weeklyGlow: CGColor = color(0xD946EF, alpha: 0.45).cgColor

    static let claudeDangerGradient: [CGColor] = [
        color(0xFB7185).cgColor,
        color(0xF43F5E).cgColor
    ]
}
