import Foundation

public enum QuotaTone: String, Equatable, Sendable {
    case normal
    case warn
    case danger

    public static func from(percent: Double) -> QuotaTone {
        if percent < 15.0 {
            return .danger
        } else if percent <= 30.0 {
            return .warn
        } else {
            return .normal
        }
    }
}

public enum QuotaWindow: String, Equatable, Sendable {
    case fiveHour = "5h"
    case weekly = "weekly"
    case other = "other"
}

public struct QuotaBucket: Equatable, Sendable {
    public let id: String
    public let name: String
    public let window: QuotaWindow
    public let remainingPercent: Double
    public let resetTime: Date?
    public let fallbackCountdown: String?
    public let isDisabled: Bool
    public let description: String?

    public init(
        id: String,
        name: String,
        window: QuotaWindow,
        remainingPercent: Double,
        resetTime: Date? = nil,
        fallbackCountdown: String? = nil,
        isDisabled: Bool = false,
        description: String? = nil
    ) {
        self.id = id
        self.name = name
        self.window = window
        self.remainingPercent = max(0.0, min(100.0, remainingPercent))
        self.resetTime = resetTime
        self.fallbackCountdown = fallbackCountdown
        self.isDisabled = isDisabled
        self.description = description
    }

    public func countdownText(
        now: Date = Date(),
        compact: Bool = false,
        includeRefreshSuffix: Bool = false
    ) -> String? {
        if let resetTime {
            return UsageFormatter.formatCountdown(
                from: now,
                to: resetTime,
                compact: compact,
                includeRefreshSuffix: includeRefreshSuffix
            )
        }
        return UsageFormatter.formatFallbackCountdown(
            fallbackCountdown,
            includeRefreshSuffix: includeRefreshSuffix
        )
    }

    public func refreshCountdownText(now: Date = Date(), compact: Bool = false) -> String? {
        countdownText(now: now, compact: compact, includeRefreshSuffix: true)
    }
}

public struct UsageSnapshot: Equatable, Sendable {
    public let gemini5h: QuotaBucket?
    public let geminiWeekly: QuotaBucket?
    public let claudeWeekly: QuotaBucket?
    public let claude5h: QuotaBucket?
    public let fetchedAt: Date
    public let source: String

    public init(
        gemini5h: QuotaBucket?,
        geminiWeekly: QuotaBucket?,
        claudeWeekly: QuotaBucket?,
        claude5h: QuotaBucket?,
        fetchedAt: Date = Date(),
        source: String = "json"
    ) {
        self.gemini5h = gemini5h
        self.geminiWeekly = geminiWeekly
        self.claudeWeekly = claudeWeekly
        self.claude5h = claude5h
        self.fetchedAt = fetchedAt
        self.source = source
    }

    public var primaryPercent: Double? {
        gemini5h?.remainingPercent ?? geminiWeekly?.remainingPercent
    }

    public var primaryTone: QuotaTone {
        guard let pct = primaryPercent else { return .normal }
        return QuotaTone.from(percent: pct)
    }

    public var hasVisibleClaude5h: Bool {
        guard let b = claude5h else { return false }
        return !b.isDisabled
    }
}

public enum ProviderExpandedCardStyle: Equatable, Sendable {
    case primaryTone(QuotaTone)
    case weekly
}

public struct ProviderExpandedCardSummary: Equatable, Sendable {
    public let iconName: String
    public let label: String
    public let percent: Double?
    public let countdown: String?
    public let style: ProviderExpandedCardStyle

    public init(
        iconName: String,
        label: String,
        percent: Double?,
        countdown: String?,
        style: ProviderExpandedCardStyle
    ) {
        self.iconName = iconName
        self.label = label
        self.percent = percent
        self.countdown = countdown
        self.style = style
    }
}

public struct ProviderSecondaryChipSummary: Equatable, Sendable {
    public let iconName: String
    public let topText: String
    public let topIsDanger: Bool
    public let topIsMuted: Bool
    public let bottomText: String
    public let bottomIsDanger: Bool
    public let bottomIsMuted: Bool

    public init(
        iconName: String,
        topText: String,
        topIsDanger: Bool,
        topIsMuted: Bool,
        bottomText: String,
        bottomIsDanger: Bool,
        bottomIsMuted: Bool
    ) {
        self.iconName = iconName
        self.topText = topText
        self.topIsDanger = topIsDanger
        self.topIsMuted = topIsMuted
        self.bottomText = bottomText
        self.bottomIsDanger = bottomIsDanger
        self.bottomIsMuted = bottomIsMuted
    }
}

public struct ProviderSummary: Equatable, Sendable {
    public let providerID: String
    public let providerName: String
    public let productIconName: String
    public let pillTag: String
    public let primaryPercent: Double?
    public let primaryCountdown: String?
    public let tone: QuotaTone
    public let isRefreshing: Bool
    public let expandedCards: [ProviderExpandedCardSummary]
    public let secondaryChip: ProviderSecondaryChipSummary?

    public init(
        providerID: String,
        providerName: String,
        productIconName: String,
        pillTag: String = "5h",
        primaryPercent: Double?,
        primaryCountdown: String? = nil,
        tone: QuotaTone,
        isRefreshing: Bool,
        expandedCards: [ProviderExpandedCardSummary] = [],
        secondaryChip: ProviderSecondaryChipSummary? = nil
    ) {
        self.providerID = providerID
        self.providerName = providerName
        self.productIconName = productIconName
        self.pillTag = pillTag
        self.primaryPercent = primaryPercent
        self.primaryCountdown = primaryCountdown
        self.tone = tone
        self.isRefreshing = isRefreshing
        self.expandedCards = expandedCards
        self.secondaryChip = secondaryChip
    }
}

public enum RefreshInterval: Int, CaseIterable, Sendable {
    case fifteenMinutes = 15
    case tenMinutes = 10
    case thirtyMinutes = 30
    case manual = 0

    public var displayTitle: String {
        switch self {
        case .fifteenMinutes: return "每 15 分钟刷新（默认）"
        case .tenMinutes: return "每 10 分钟刷新"
        case .thirtyMinutes: return "每 30 分钟刷新"
        case .manual: return "仅手动刷新"
        }
    }

    public var shortStatus: String {
        switch self {
        case .fifteenMinutes: return "自动刷新：每 15 分钟"
        case .tenMinutes: return "自动刷新：每 10 分钟"
        case .thirtyMinutes: return "自动刷新：每 30 分钟"
        case .manual: return "自动刷新：仅手动"
        }
    }

    public var timeInterval: TimeInterval? {
        rawValue > 0 ? TimeInterval(rawValue * 60) : nil
    }
}

public enum UsageFormatter {
    /// Upstream emits Unix epoch zero (1970-01-01 00:00 UTC / 1970-01-01 08:00 CST) or earlier
    /// when a quota bucket has not started counting down yet.
    public static let minimumValidResetTimestamp: TimeInterval = 86_400

    public static func isValidResetTime(_ date: Date) -> Bool {
        date.timeIntervalSince1970 > minimumValidResetTimestamp
    }

    public static func formatPercent(_ value: Double?, decimals: Int = 1) -> String {
        guard let value else { return "--%" }
        return String(format: "%.\(decimals)f%%", value)
    }

    public static func formatCountdown(
        from now: Date,
        to target: Date,
        compact: Bool = false,
        includeRefreshSuffix: Bool = false
    ) -> String? {
        guard isValidResetTime(target) else {
            return nil
        }
        let delta = Int(target.timeIntervalSince(now))
        if delta <= 60 {
            return "即将刷新"
        }
        let totalMinutes = delta / 60
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        let duration: String
        if days > 0 {
            if compact {
                duration = "\(days)d \(hours)h"
            } else {
                duration = minutes > 0 ? "\(days)d \(hours)h \(minutes)m" : "\(days)d \(hours)h"
            }
        } else if hours > 0 {
            duration = "\(hours)h \(minutes)m"
        } else {
            duration = "\(minutes)m"
        }
        return includeRefreshSuffix ? "\(duration) 后刷新" : duration
    }

    public static func formatFallbackCountdown(_ raw: String?, includeRefreshSuffix: Bool = false) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "--" else {
            return nil
        }
        guard includeRefreshSuffix else {
            return trimmed
        }
        if trimmed == "即将刷新" || trimmed.hasSuffix("后刷新") {
            return trimmed
        }
        return "\(trimmed) 后刷新"
    }

    public static func formatUpdatedTime(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "尚未更新" }
        let elapsed = max(0, Int(now.timeIntervalSince(date)))
        if elapsed < 45 {
            return "刚刚"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }
}
