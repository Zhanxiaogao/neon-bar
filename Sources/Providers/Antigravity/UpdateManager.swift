import Foundation

public enum CLIUpdateState: Equatable, Sendable {
    case unknown
    case checking
    case upToDate(version: String)
    case updateAvailable(latestVersion: String?, message: String)
    case updating
    case updated(newVersion: String, message: String)
    case checkFailed(String)
    case updateFailed(reason: String, latestVersion: String?)

    public var badgeTitle: String {
        switch self {
        case .unknown:
            return "检查更新"
        case .checking:
            return "检查中…"
        case .upToDate:
            return "已是最新"
        case .updateAvailable(let latest, _):
            if let latest, !latest.isEmpty {
                return "立即更新 \(latest)"
            }
            return "立即更新"
        case .updating:
            return "更新中…"
        case .updated:
            return "已更新"
        case .checkFailed:
            return "检查失败 · 重试"
        case .updateFailed:
            return "更新失败 · 重试"
        }
    }

    public var isHighlighted: Bool {
        if case .updateAvailable = self { return true }
        return false
    }

    public var isBusy: Bool {
        switch self {
        case .checking, .updating: return true
        default: return false
        }
    }

    public var showsInstallButton: Bool {
        switch self {
        case .updateAvailable, .updating, .updateFailed:
            return true
        case .unknown, .checking, .upToDate, .updated, .checkFailed:
            return false
        }
    }

    public var canTriggerCheck: Bool {
        switch self {
        case .unknown, .upToDate, .updated, .checkFailed:
            return true
        case .checking, .updateAvailable, .updating, .updateFailed:
            return false
        }
    }

    public var canTriggerInstall: Bool {
        switch self {
        case .updateAvailable, .updateFailed:
            return true
        case .unknown, .checking, .upToDate, .updating, .updated, .checkFailed:
            return false
        }
    }
}

public enum CLIUpdateCheckError: Error, LocalizedError, Equatable, Sendable {
    case invalidManifestURL(String)
    case httpStatus(Int)
    case invalidManifestPayload
    case invalidVersion(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidManifestURL(let raw):
            return "远端版本地址无效：\(raw)"
        case .httpStatus(let code):
            return "远端版本接口返回 HTTP \(code)"
        case .invalidManifestPayload:
            return "远端版本清单解析失败"
        case .invalidVersion(let raw):
            return "远端版本号格式无效：\(raw)"
        case .networkError(let detail):
            return detail
        }
    }
}

public enum CLIUpdateParser {
    public struct RemoteManifest: Decodable, Equatable, Sendable {
        public let version: String
        public let url: String?
        public let sha512: String?
    }

    /// Official read-only manifest server used by `agy`'s built-in updater (`GetManifestURLFromBase`).
    public static let defaultReleaseBaseURL = "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app"

    public static var currentDarwinGoArch: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "amd64"
        #endif
    }

    public static func manifestURL(
        baseURL: String = defaultReleaseBaseURL,
        arch: String = currentDarwinGoArch
    ) -> URL? {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedBase.isEmpty else { return nil }
        return URL(string: "\(trimmedBase)/manifests/darwin_\(arch).json")
    }

    public static func parseRemoteManifestVersion(from data: Data) throws -> String {
        guard let manifest = try? JSONDecoder().decode(RemoteManifest.self, from: data) else {
            throw CLIUpdateCheckError.invalidManifestPayload
        }
        let trimmed = manifest.version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !parseVersionComponents(trimmed).isEmpty else {
            throw CLIUpdateCheckError.invalidVersion(trimmed)
        }
        return normalizeVersion(trimmed)
    }

    public static func evaluateRemoteVersion(
        currentVersion: String,
        remoteVersion: String
    ) -> CLIUpdateState {
        let currentComponents = parseVersionComponents(currentVersion)
        let remoteComponents = parseVersionComponents(remoteVersion)
        guard !currentComponents.isEmpty, !remoteComponents.isEmpty else {
            return .unknown
        }

        let formattedCurrent = normalizeVersion(currentVersion)
        let formattedRemote = normalizeVersion(remoteVersion)
        if compareSemver(formattedRemote, formattedCurrent) > 0 {
            return .updateAvailable(
                latestVersion: formattedRemote,
                message: "发现新版本 \(formattedRemote)"
            )
        }
        return .upToDate(version: formattedCurrent)
    }

    public static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        return trimmed.hasPrefix("v") ? trimmed : "v\(trimmed)"
    }

    public static func hasValidSemver(_ version: String) -> Bool {
        !parseVersionComponents(version).isEmpty
    }

    public static func proxyDictionary(
        fromEnvironment env: [String: String]
    ) -> [AnyHashable: Any]? {
        let candidates = [
            env["HTTPS_PROXY"],
            env["https_proxy"],
            env["HTTP_PROXY"],
            env["http_proxy"]
        ]
        guard let raw = candidates.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) else {
            return nil
        }
        return proxyDictionary(fromURLString: raw)
    }

    public static func proxyDictionary(fromURLString raw: String) -> [AnyHashable: Any]? {
        let normalized = raw.contains("://") ? raw : "http://\(raw)"
        guard let components = URLComponents(string: normalized),
              let host = components.host, !host.isEmpty,
              let port = components.port, port > 0 else {
            return nil
        }
        let scheme = (components.scheme ?? "http").lowercased()
        if scheme.hasPrefix("socks") {
            return [
                kCFNetworkProxiesSOCKSEnable as String: 1,
                kCFNetworkProxiesSOCKSProxy as String: host,
                kCFNetworkProxiesSOCKSPort as String: port
            ]
        }
        return [
            kCFNetworkProxiesHTTPEnable as String: 1,
            kCFNetworkProxiesHTTPProxy as String: host,
            kCFNetworkProxiesHTTPPort as String: port,
            kCFNetworkProxiesHTTPSEnable as String: 1,
            kCFNetworkProxiesHTTPSProxy as String: host,
            kCFNetworkProxiesHTTPSPort as String: port
        ]
    }

    public static func parseUpdateOutput(
        stdout: String,
        stderr: String,
        exitCode: Int32,
        previousVersion: String,
        currentVersionAfterRun: String,
        targetLatestVersion: String? = nil
    ) -> CLIUpdateState {
        let combined = UsageParser.stripANSI([stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = combined.lowercased()

        if exitCode == 0 {
            if lower.contains("already on the latest") || lower.contains("up to date") {
                return .upToDate(version: currentVersionAfterRun)
            }
            if lower.contains("update successful") || compareSemver(currentVersionAfterRun, previousVersion) > 0 {
                return .updated(
                    newVersion: currentVersionAfterRun,
                    message: "更新成功！当前版本 \(currentVersionAfterRun)（新开会话生效）"
                )
            }
            return .upToDate(version: currentVersionAfterRun)
        }

        let summary = combined
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .last ?? "agy update 退出码 \(exitCode)"
        return .updateFailed(
            reason: String(summary.prefix(120)),
            latestVersion: targetLatestVersion
        )
    }

    public static func compareSemver(_ lhs: String, _ rhs: String) -> Int {
        let a = parseVersionComponents(lhs)
        let b = parseVersionComponents(rhs)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv ? 1 : -1 }
        }
        return 0
    }

    private static func parseVersionComponents(_ str: String) -> [Int] {
        let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^v", with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet(charactersIn: "-+ "))
            .first ?? ""
        guard !clean.isEmpty else { return [] }
        let rawParts = clean.split(separator: ".", omittingEmptySubsequences: false)
        var parsed: [Int] = []
        parsed.reserveCapacity(rawParts.count)
        for part in rawParts {
            guard !part.isEmpty, let value = Int(part), value >= 0 else {
                return []
            }
            parsed.append(value)
        }
        return parsed
    }
}
