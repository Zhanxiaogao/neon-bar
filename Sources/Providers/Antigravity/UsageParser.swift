import Foundation

public enum UsageParseError: Error, LocalizedError, Equatable {
    case emptyOutput
    case noQuotaDataFound
    case invalidJSON

    public var errorDescription: String? {
        switch self {
        case .emptyOutput:
            return "agy /usage 返回空输出"
        case .noQuotaDataFound:
            return "未能从 agy /usage 输出中解析出有效额度数据"
        case .invalidJSON:
            return "agy /usage JSON 结构解析失败"
        }
    }
}

public enum UsageParser {
    /// Removes ANSI escape sequences (CSI, OSC, and single-char escapes) and normalizes CR/LF.
    public static func stripANSI(_ input: String) -> String {
        var result = input
        let esc = "\u{001B}"
        let bel = "\u{0007}"
        let patterns = [
            "\(esc)\\[[0-9;?]*[ -/]*[@-~]",
            "\(esc)\\][^\\\(bel)\(esc)]*(?:\(bel)|\(esc)\\\\)",
            "\(esc)[()][A-Z0-9]",
            "\(esc)[=><]"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: "")
            }
        }
        result = result.replacingOccurrences(of: "\r\n", with: "\n")
        result = result.replacingOccurrences(of: "\r", with: "\n")
        return result
    }

    /// Parses either `agy -p "/usage" --output-format json` output or plain/ANSI text `/usage` output.
    public static func parse(_ rawOutput: String, now: Date = Date()) throws -> UsageSnapshot {
        let cleaned = stripANSI(rawOutput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw UsageParseError.emptyOutput
        }

        if let jsonSnapshot = try? parseJSON(cleaned, now: now) {
            return jsonSnapshot
        }

        return try parsePlainText(cleaned, now: now)
    }

    // MARK: - JSON Format Parser

    private struct JSONPayload: Decodable {
        let status: String?
        let response: String?
        let command: CommandBlock?

        struct CommandBlock: Decodable {
            let name: String?
            let data: UsageData?
        }

        struct UsageData: Decodable {
            let groups: [Group]?
        }

        struct Group: Decodable {
            let name: String
            let buckets: [Bucket]?
        }

        struct Bucket: Decodable {
            let id: String?
            let name: String
            let description: String?
            let window: String?
            let remaining_fraction: Double?
            let reset_time: String?
            let disabled: Bool?
        }
    }

    private static func parseJSON(_ cleaned: String, now: Date) throws -> UsageSnapshot {
        guard let firstBrace = cleaned.firstIndex(of: "{"),
              let lastBrace = cleaned.lastIndex(of: "}"),
              firstBrace <= lastBrace else {
            throw UsageParseError.invalidJSON
        }

        let jsonSlice = String(cleaned[firstBrace...lastBrace])
        guard let data = jsonSlice.data(using: .utf8) else {
            throw UsageParseError.invalidJSON
        }

        let decoder = JSONDecoder()
        let payload = try decoder.decode(JSONPayload.self, from: data)

        var gemini5h: QuotaBucket?
        var geminiWeekly: QuotaBucket?
        var claudeWeekly: QuotaBucket?
        var claude5h: QuotaBucket?

        if let groups = payload.command?.data?.groups, !groups.isEmpty {
            for group in groups {
                let lowerGroup = group.name.lowercased()
                let isGemini = lowerGroup.contains("gemini")
                let isClaude = lowerGroup.contains("claude") || lowerGroup.contains("gpt") || lowerGroup.contains("3p")

                for b in group.buckets ?? [] {
                    let window = classifyWindow(id: b.id, window: b.window, name: b.name)
                    let disabled = b.disabled ?? false
                    let pct = (b.remaining_fraction ?? 0.0) * 100.0
                    let parsedResetDate = b.reset_time.flatMap { parseDate($0) }
                    let resetDate = parsedResetDate.flatMap { UsageFormatter.isValidResetTime($0) ? $0 : nil }
                    let fallback = parsedResetDate != nil && resetDate == nil
                        ? nil
                        : b.description.flatMap { extractCountdownFromDescription($0) }
                    let bucket = QuotaBucket(
                        id: b.id ?? "\(lowerGroup)-\(window.rawValue)",
                        name: b.name,
                        window: window,
                        remainingPercent: pct,
                        resetTime: resetDate,
                        fallbackCountdown: fallback,
                        isDisabled: disabled,
                        description: b.description
                    )

                    if isGemini {
                        if window == .fiveHour {
                            gemini5h = bucket
                        } else if window == .weekly {
                            geminiWeekly = bucket
                        }
                    } else if isClaude {
                        if window == .weekly {
                            claudeWeekly = bucket
                        } else if window == .fiveHour {
                            claude5h = bucket
                        }
                    }
                }
            }

            if gemini5h != nil || geminiWeekly != nil || claudeWeekly != nil || claude5h != nil {
                return UsageSnapshot(
                    gemini5h: gemini5h,
                    geminiWeekly: geminiWeekly,
                    claudeWeekly: claudeWeekly,
                    claude5h: claude5h,
                    fetchedAt: now,
                    source: "json"
                )
            }
        }

        if let responseText = payload.response, !responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try parsePlainText(responseText, now: now)
        }

        throw UsageParseError.noQuotaDataFound
    }

    // MARK: - Plain / ANSI Text Parser

    private static func parsePlainText(_ text: String, now: Date) throws -> UsageSnapshot {
        var gemini5h: QuotaBucket?
        var geminiWeekly: QuotaBucket?
        var claudeWeekly: QuotaBucket?
        var claude5h: QuotaBucket?

        var currentSection: String = ""
        let lines = text.components(separatedBy: .newlines)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let lower = line.lowercased()

            let isGeminiLine = lower.contains("gemini")
            let isClaudeLine = lower.contains("claude") || lower.contains("gpt")

            if isGeminiLine && !lower.contains("limit") && !lower.contains("%") && !lower.contains("disabled") {
                currentSection = "gemini"
                continue
            }
            if isClaudeLine && !lower.contains("limit") && !lower.contains("%") && !lower.contains("disabled") {
                currentSection = "claude"
                continue
            }

            let targetGroup: String
            if isGeminiLine {
                targetGroup = "gemini"
            } else if isClaudeLine {
                targetGroup = "claude"
            } else {
                targetGroup = currentSection
            }
            guard !targetGroup.isEmpty else { continue }

            let window = classifyWindow(id: nil, window: nil, name: line)
            guard window == .fiveHour || window == .weekly else { continue }

            let isDisabled = lower.contains("disabled")
            let percent = extractPercentage(from: line)
            guard isDisabled || percent != nil else { continue }

            let parsedResetDate = extractDate(from: line)
            let resetDate = parsedResetDate.flatMap { UsageFormatter.isValidResetTime($0) ? $0 : nil }
            let fallbackCountdown = parsedResetDate != nil && resetDate == nil
                ? nil
                : extractCountdownFromDescription(line)

            let bucket = QuotaBucket(
                id: "\(targetGroup)-\(window.rawValue)",
                name: window == .fiveHour ? "Five Hour Limit Remaining" : "Weekly Limit Remaining",
                window: window,
                remainingPercent: percent ?? 0.0,
                resetTime: resetDate,
                fallbackCountdown: fallbackCountdown,
                isDisabled: isDisabled
            )

            if targetGroup == "gemini" {
                if window == .fiveHour {
                    gemini5h = bucket
                } else {
                    geminiWeekly = bucket
                }
            } else if targetGroup == "claude" {
                if window == .weekly {
                    claudeWeekly = bucket
                } else {
                    claude5h = bucket
                }
            }
        }

        guard gemini5h != nil || geminiWeekly != nil || claudeWeekly != nil || claude5h != nil else {
            throw UsageParseError.noQuotaDataFound
        }

        return UsageSnapshot(
            gemini5h: gemini5h,
            geminiWeekly: geminiWeekly,
            claudeWeekly: claudeWeekly,
            claude5h: claude5h,
            fetchedAt: now,
            source: "text"
        )
    }

    // MARK: - Helpers

    private static func classifyWindow(id: String?, window: String?, name: String) -> QuotaWindow {
        let combined = [id, window, name].compactMap { $0?.lowercased() }.joined(separator: " ")
        if combined.contains("5h") || combined.contains("five hour") || combined.contains("5-hour") || combined.contains("5 小时") {
            return .fiveHour
        }
        if combined.contains("weekly") || combined.contains("week") || combined.contains("每周") {
            return .weekly
        }
        return .other
    }

    private static func extractPercentage(from line: String) -> Double? {
        guard let regex = try? NSRegularExpression(pattern: "([0-9]{1,3}(?:\\.[0-9]+)?)\\s*%") else {
            return nil
        }
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              let numRange = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return Double(line[numRange])
    }

    private static func extractDate(from line: String) -> Date? {
        // ISO 8601 UTC timestamp e.g. 2026-12-01T06:31:45Z
        if let regex = try? NSRegularExpression(pattern: "\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}(?:\\.\\d+)?(?:Z|[+-]\\d{2}:?\\d{2})"),
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let r = Range(match.range, in: line),
           let date = parseDate(String(line[r])) {
            return date
        }

        // Human readable timestamp e.g. 2026-12-03 15:01 CST
        if let regex = try? NSRegularExpression(pattern: "\\d{4}-\\d{2}-\\d{2}\\s+\\d{2}:\\d{2}(?::\\d{2})?(?:\\s+[A-Z]{2,5})?"),
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let r = Range(match.range, in: line),
           let date = parseDate(String(line[r])) {
            return date
        }
        return nil
    }

    public static func parseDate(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)

        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoWithFrac.date(from: trimmed) { return d }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }

        // Handle "2026-12-03 15:01 CST" (note: CST in China is UTC+8; Foundation zzz maps CST to US Central -0600, so handle CST explicitly for local timezone)
        if trimmed.hasSuffix(" CST") {
            let withoutTZ = String(trimmed.dropLast(4)).trimmingCharacters(in: .whitespaces)
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone.current
            for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
                df.dateFormat = fmt
                if let d = df.date(from: withoutTZ) { return d }
            }
        }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy-MM-dd HH:mm:ss zzz", "yyyy-MM-dd HH:mm zzz", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            df.dateFormat = fmt
            if let d = df.date(from: trimmed) { return d }
        }

        return nil
    }

    private static func extractCountdownFromDescription(_ text: String) -> String? {
        // Matches compact countdown like "2d 3h 54m", "2d 1h", "3h 24m", "45m"
        let compactPatterns = [
            "\\b\\d+d\\s+\\d+h\\s+\\d+m\\b",
            "\\b\\d+d\\s+\\d+h\\b",
            "\\b\\d+h\\s+\\d+m\\b",
            "\\b\\d+m\\b"
        ]
        for pattern in compactPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(match.range, in: text) {
                return String(text[r]).trimmingCharacters(in: .whitespaces)
            }
        }

        // Matches English description like "2 days, 3 hours" or "2 hours, 55 minutes"
        var parts: [String] = []
        let units: [(String, String)] = [
            ("(\\d+)\\s+days?", "d"),
            ("(\\d+)\\s+hours?", "h"),
            ("(\\d+)\\s+minutes?", "m")
        ]
        for (pattern, suffix) in units {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(match.range(at: 1), in: text) {
                parts.append("\(text[r])\(suffix)")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
