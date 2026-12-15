import Darwin
import Foundation

enum AgyRunnerError: Error, LocalizedError, Equatable, Sendable {
    case binaryNotFound(String)
    case alreadyRunning
    case networkUnavailable(String?)
    case authenticationRequired(String?)
    case spawnFailed(Int32)
    case timedOut(TimeInterval)
    case nonZeroExit(Int32, String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let path):
            return "未找到 agy 可执行文件：\(path)"
        case .alreadyRunning:
            return "已有刷新任务正在执行"
        case .networkUnavailable:
            return "网络未就绪，已跳过本次刷新"
        case .authenticationRequired:
            return "Antigravity 未登录，请先在终端或 Orca 中完成登录"
        case .spawnFailed(let code):
            return "启动 agy 子进程失败 (errno=\(code))"
        case .timedOut(let sec):
            return "获取 agy /usage 超时（\(Int(sec))s）"
        case .nonZeroExit(let status, let detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "agy 返回异常退出码 \(status)" : "agy 退出码 \(status)：\(trimmed.prefix(120))"
        }
    }
}

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class LockedResultBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?

    func set(_ newValue: T) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> T? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class AgyRunner: @unchecked Sendable {
    enum NetworkPreflightRoute: Equatable, Sendable {
        case directOrSystem
        case localFallbackProxy(String)

        var fallbackProxyURL: String? {
            if case .localFallbackProxy(let url) = self {
                return url
            }
            return nil
        }
    }

    struct ProcessResult: Equatable, Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    typealias NetworkPreflightHandler = @Sendable () -> Result<NetworkPreflightRoute, Error>
    typealias ProcessExecutor = @Sendable (
        _ executable: String,
        _ arguments: [String],
        _ workingDirectory: String,
        _ environment: [String: String],
        _ timeout: TimeInterval
    ) throws -> ProcessResult
    typealias PTYExecutor = @Sendable (
        _ executable: String,
        _ workingDirectory: String,
        _ environment: [String: String],
        _ timeout: TimeInterval
    ) throws -> String

    static let shared = AgyRunner()

    static let defaultPreflightURL = URL(string: "https://www.gstatic.com/generate_204")!
    static let localFallbackProxyURLString = "http://127.0.0.1:7890"
    static let preflightPrimaryTimeout: TimeInterval = 3.5
    static let preflightFallbackTimeout: TimeInterval = 2.5

    private let stateLock = NSLock()
    private var _isRunning = false
    private var _cachedVersion: String?
    private let workQueue = DispatchQueue(label: "com.yuyu.neonbar.runner", qos: .userInitiated)
    private let versionQueue = DispatchQueue(label: "com.yuyu.neonbar.version", qos: .userInitiated)

    private let agyPathProvider: (@Sendable () -> String)?
    private let executableExistsProvider: (@Sendable (String) -> Bool)?
    private let networkPreflightHandler: NetworkPreflightHandler?
    private let processExecutorHandler: ProcessExecutor?
    private let ptyExecutorHandler: PTYExecutor?
    private let enableBrainCleanup: Bool

    init(
        agyPathProvider: (@Sendable () -> String)? = nil,
        executableExists: (@Sendable (String) -> Bool)? = nil,
        networkPreflight: NetworkPreflightHandler? = nil,
        processExecutor: ProcessExecutor? = nil,
        ptyExecutor: PTYExecutor? = nil,
        enableBrainCleanup: Bool = true
    ) {
        self.agyPathProvider = agyPathProvider
        self.executableExistsProvider = executableExists
        self.networkPreflightHandler = networkPreflight
        self.processExecutorHandler = processExecutor
        self.ptyExecutorHandler = ptyExecutor
        self.enableBrainCleanup = enableBrainCleanup
    }

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isRunning
    }

    var agyPath: String {
        if let custom = agyPathProvider {
            return custom()
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/bin/agy",
            "\(home)/.local/bin/agy",
            "/usr/local/bin/agy",
            "/opt/homebrew/bin/agy"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "\(home)/bin/agy"
    }

    private func isExecutableAvailable(at path: String) -> Bool {
        if let custom = executableExistsProvider {
            return custom(path)
        }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    var trustedWorkingDirectory: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let preferred = "\(home)/.orca/bots/bot"
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: preferred, isDirectory: &isDir), isDir.boolValue {
            return preferred
        }
        return home
    }

    func buildEnvironment(
        disableAutoUpdate: Bool,
        disableBrowserLaunch: Bool = true,
        fallbackProxyURL: String? = nil,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var env = baseEnvironment
        // Strip host IDE / worker tracking env vars and any inherited auto-update suppression flag
        for key in Array(env.keys) {
            if key.hasPrefix("ORCA_") || key.hasPrefix("ANTIGRAVITY_") || key == "AGY_CLI_DISABLE_AUTO_UPDATE" {
                env.removeValue(forKey: key)
            }
        }
        if disableAutoUpdate {
            env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        }
        if disableBrowserLaunch {
            // `agy` checks SSH session env vars before invoking macOS `open <oauth_url>`,
            // so setting SSH_CONNECTION suppresses automatic browser launch even on legacy paths.
            env["SSH_CONNECTION"] = "1"
            env["NO_BROWSER"] = "1"
            env["BROWSER"] = "/usr/bin/false"
        }
        if let fallbackProxyURL,
           !fallbackProxyURL.isEmpty,
           CLIUpdateParser.proxyDictionary(fromEnvironment: env) == nil {
            env["HTTPS_PROXY"] = fallbackProxyURL
            env["HTTP_PROXY"] = fallbackProxyURL
        }
        env["HOME"] = home
        env["USER"] = NSUserName()
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        env["TERM"] = "xterm-256color"
        let defaultPath = "\(home)/bin:\(home)/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(home)/bin:\(home)/.local/bin:\(existing)"
        } else {
            env["PATH"] = defaultPath
        }
        return env
    }

    func fetchVersion(forceRefresh: Bool = false, completion: @escaping @Sendable (String) -> Void) {
        stateLock.lock()
        if !forceRefresh, let cached = _cachedVersion {
            stateLock.unlock()
            completion(cached)
            return
        }
        stateLock.unlock()

        versionQueue.async { [weak self] in
            guard let self else { return }
            let version = self.readVersionSync()
            completion(version)
        }
    }

    private func readVersionSync() -> String {
        let path = self.agyPath
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return "CLI"
        }
        do {
            let res = try self.runProcessInGroup(
                executable: path,
                arguments: ["--version"],
                workingDirectory: self.trustedWorkingDirectory,
                environment: self.buildEnvironment(disableAutoUpdate: true),
                timeout: 8.0
            )
            let cleaned = UsageParser.stripANSI(res.stdout)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let display = cleaned.isEmpty ? "CLI" : (cleaned.hasPrefix("v") ? cleaned : "v\(cleaned)")
            if display != "CLI" {
                self.stateLock.lock()
                self._cachedVersion = display
                self.stateLock.unlock()
            }
            return display
        } catch {
            AppLogger.shared.warn("Failed to read agy --version: \(error.localizedDescription)")
            return "CLI"
        }
    }

    private let updateLock = NSLock()
    private var _isUpdating = false
    private let updateQueue = DispatchQueue(label: "com.yuyu.neonbar.updater", qos: .userInitiated)

    private let remoteCheckLock = NSLock()
    private var _isCheckingRemoteVersion = false
    private var _pendingRemoteCheckCompletions: [@Sendable (Result<String, Error>) -> Void] = []

    /// Read-only query against `agy`'s official manifest endpoint (`manifests/darwin_<arch>.json`).
    /// Never downloads binaries and never invokes `agy update`.
    func fetchRemoteLatestVersion(
        baseURL: String = CLIUpdateParser.defaultReleaseBaseURL,
        completion: @escaping @Sendable (Result<String, Error>) -> Void
    ) {
        remoteCheckLock.lock()
        _pendingRemoteCheckCompletions.append(completion)
        if _isCheckingRemoteVersion {
            remoteCheckLock.unlock()
            return
        }
        _isCheckingRemoteVersion = true
        remoteCheckLock.unlock()

        guard let url = CLIUpdateParser.manifestURL(baseURL: baseURL) else {
            finishRemoteVersionCheck(.failure(CLIUpdateCheckError.invalidManifestURL(baseURL)))
            return
        }

        let start = Date()
        let envProxy = CLIUpdateParser.proxyDictionary(fromEnvironment: ProcessInfo.processInfo.environment)
        let hasExplicitEnvProxy = envProxy != nil
        performManifestRequest(url: url, proxyDictionary: envProxy, timeout: 8.0) { [weak self] primaryResult in
            guard let self else { return }
            switch primaryResult {
            case .success(let version):
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                AppLogger.shared.info("Fetched remote agy manifest version \(version) in \(elapsedMs)ms (\(url.lastPathComponent))")
                self.finishRemoteVersionCheck(.success(version))
            case .failure(let primaryError):
                // If no explicit env proxy was configured and transport failed (e.g. non-system-proxy mode
                // where local proxy listens on 127.0.0.1:7890), try local proxy once.
                if !hasExplicitEnvProxy, self.shouldRetryViaLocalFallbackProxy(primaryError) {
                    let fallbackProxy = CLIUpdateParser.proxyDictionary(fromURLString: "http://127.0.0.1:7890")
                    self.performManifestRequest(url: url, proxyDictionary: fallbackProxy, timeout: 6.0) { [weak self] fallbackResult in
                        guard let self else { return }
                        switch fallbackResult {
                        case .success(let version):
                            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                            AppLogger.shared.info(
                                "Fetched remote agy manifest version \(version) via fallback proxy 127.0.0.1:7890 in \(elapsedMs)ms"
                            )
                            self.finishRemoteVersionCheck(.success(version))
                        case .failure:
                            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                            AppLogger.shared.warn("Remote agy version check failed after \(elapsedMs)ms: \(primaryError.localizedDescription)")
                            self.finishRemoteVersionCheck(.failure(primaryError))
                        }
                    }
                    return
                }
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                AppLogger.shared.warn("Remote agy version check failed after \(elapsedMs)ms: \(primaryError.localizedDescription)")
                self.finishRemoteVersionCheck(.failure(primaryError))
            }
        }
    }

    private func finishRemoteVersionCheck(_ result: Result<String, Error>) {
        remoteCheckLock.lock()
        let completions = _pendingRemoteCheckCompletions
        _pendingRemoteCheckCompletions.removeAll()
        _isCheckingRemoteVersion = false
        remoteCheckLock.unlock()

        for callback in completions {
            callback(result)
        }
    }

    private func shouldRetryViaLocalFallbackProxy(_ error: Error) -> Bool {
        if case CLIUpdateCheckError.networkError = error {
            return true
        }
        return false
    }

    private func performManifestRequest(
        url: URL,
        proxyDictionary: [AnyHashable: Any]?,
        timeout: TimeInterval,
        completion: @escaping @Sendable (Result<String, Error>) -> Void
    ) {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 2.0
        config.httpAdditionalHeaders = [
            "Accept": "application/json",
            "Cache-Control": "no-cache"
        ]
        if let proxyDictionary {
            config.connectionProxyDictionary = proxyDictionary
        }

        let session = URLSession(configuration: config)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"

        let task = session.dataTask(with: request) { data, response, error in
            defer { session.finishTasksAndInvalidate() }

            if let error {
                let nsErr = error as NSError
                let message: String
                if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorTimedOut {
                    message = "请求超时（\(Int(timeout))s）"
                } else {
                    message = String(error.localizedDescription.prefix(120))
                }
                completion(.failure(CLIUpdateCheckError.networkError(message)))
                return
            }

            guard let http = response as? HTTPURLResponse else {
                completion(.failure(CLIUpdateCheckError.invalidManifestPayload))
                return
            }
            guard http.statusCode == 200 else {
                completion(.failure(CLIUpdateCheckError.httpStatus(http.statusCode)))
                return
            }
            guard let data, !data.isEmpty else {
                completion(.failure(CLIUpdateCheckError.invalidManifestPayload))
                return
            }

            do {
                let version = try CLIUpdateParser.parseRemoteManifestVersion(from: data)
                completion(.success(version))
            } catch {
                completion(.failure(error))
            }
        }
        task.resume()
    }

    func runCLIUpdate(
        previousVersion: String,
        completion: @escaping @Sendable (CLIUpdateState, String) -> Void
    ) {
        updateLock.lock()
        if _isUpdating {
            updateLock.unlock()
            AppLogger.shared.info("Skipped duplicate agy update because an update is already running")
            return
        }
        _isUpdating = true
        updateLock.unlock()

        updateQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.updateLock.lock()
                self._isUpdating = false
                self.updateLock.unlock()
            }

            let start = Date()
            let path = self.agyPath
            guard FileManager.default.isExecutableFile(atPath: path) else {
                completion(.updateFailed(reason: "未找到 agy 可执行文件：\(path)", latestVersion: nil), previousVersion)
                return
            }

            AppLogger.shared.info("Starting agy update (current=\(previousVersion))")
            do {
                let res = try self.runProcessInGroup(
                    executable: path,
                    arguments: ["update"],
                    workingDirectory: self.trustedWorkingDirectory,
                    environment: self.buildEnvironment(disableAutoUpdate: false),
                    timeout: 120.0
                )
                let newVersion = self.readVersionSync()
                let state = CLIUpdateParser.parseUpdateOutput(
                    stdout: res.stdout,
                    stderr: res.stderr,
                    exitCode: res.exitCode,
                    previousVersion: previousVersion,
                    currentVersionAfterRun: newVersion
                )
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                AppLogger.shared.info(
                    "Finished agy update in \(elapsedMs)ms (exit=\(res.exitCode), version=\(newVersion), state=\(state.badgeTitle))"
                )
                completion(state, newVersion)
            } catch {
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                AppLogger.shared.error("agy update failed after \(elapsedMs)ms: \(error.localizedDescription)")
                completion(.updateFailed(reason: error.localizedDescription, latestVersion: nil), previousVersion)
            }
        }
    }

    // MARK: - Network Preflight & Failure Classification

    static func isReachablePreflightResponse(statusCode: Int, url: URL) -> Bool {
        if url.path == "/generate_204" {
            return statusCode == 204
        }
        return (200...499).contains(statusCode)
    }

    static func containsAuthenticationFailure(_ rawText: String) -> Bool {
        let lower = UsageParser.stripANSI(rawText).lowercased()
        let markers = [
            "not logged into",
            "not logged in",
            "please sign in",
            "sign in",
            "authentication required",
            "auth_required",
            "headless_auth_required",
            "starting oauth",
            "accounts.google.com",
            "oauth2/auth",
            "visit the url to log in",
            "waiting for authentication",
            "run 'agy login'",
            "unauthenticated",
            "invalid_grant"
        ]
        return markers.contains { lower.contains($0) }
    }

    static func containsNetworkFailure(_ rawText: String) -> Bool {
        let lower = UsageParser.stripANSI(rawText).lowercased()
        let markers = [
            "proxyconnect",
            "connection refused",
            "no such host",
            "network is unreachable",
            "no route to host",
            "i/o timeout",
            "context deadline exceeded",
            "dial tcp",
            "tls handshake timeout",
            "connection reset by peer",
            "unexpected eof",
            "could not resolve host",
            "service unavailable"
        ]
        return markers.contains { lower.contains($0) }
    }

    static func isUnsupportedUsageSubcommand(_ rawText: String) -> Bool {
        let lower = UsageParser.stripANSI(rawText).lowercased()
        let markers = [
            "unknown subcommand",
            "unknown command",
            "unknown flag",
            "flag provided but not defined"
        ]
        return markers.contains { lower.contains($0) }
    }

    static func classifyUsageFailure(exitCode: Int32, stdout: String, stderr: String) -> AgyRunnerError? {
        let combined = [stderr, stdout]
            .map { UsageParser.stripANSI($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        if containsAuthenticationFailure(combined) {
            return .authenticationRequired(combined.isEmpty ? nil : String(combined.prefix(200)))
        }
        if exitCode != 0 && containsNetworkFailure(combined) {
            return .networkUnavailable(combined.isEmpty ? nil : String(combined.prefix(200)))
        }
        return nil
    }

    /// PTY fallback is strictly prohibited for authentication, network, timeout, or non-zero exit failures.
    /// It may only be considered when a non-interactive command exited 0 but returned an unrecognized format.
    static func shouldAllowPTYFallback(after error: Error) -> Bool {
        error is UsageParseError
    }

    private enum PreflightProbeOutcome: Sendable {
        case reachable
        case unreachable(String)
    }

    func checkNetworkConnectivitySync(
        url: URL = AgyRunner.defaultPreflightURL,
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        primaryTimeout: TimeInterval = AgyRunner.preflightPrimaryTimeout,
        fallbackTimeout: TimeInterval = AgyRunner.preflightFallbackTimeout
    ) -> Result<NetworkPreflightRoute, Error> {
        let envProxy = CLIUpdateParser.proxyDictionary(fromEnvironment: baseEnvironment)
        let hasExplicitEnvProxy = envProxy != nil

        let primaryResult = performPreflightProbeSync(
            url: url,
            proxyDictionary: envProxy,
            timeout: primaryTimeout
        )
        switch primaryResult {
        case .reachable:
            return .success(.directOrSystem)
        case .unreachable(let primaryDetail):
            if !hasExplicitEnvProxy,
               let fallbackProxy = CLIUpdateParser.proxyDictionary(fromURLString: Self.localFallbackProxyURLString) {
                let fallbackResult = performPreflightProbeSync(
                    url: url,
                    proxyDictionary: fallbackProxy,
                    timeout: fallbackTimeout
                )
                if case .reachable = fallbackResult {
                    AppLogger.shared.info(
                        "Network preflight succeeded via local fallback proxy \(Self.localFallbackProxyURLString)"
                    )
                    return .success(.localFallbackProxy(Self.localFallbackProxyURLString))
                }
            }
            return .failure(AgyRunnerError.networkUnavailable(primaryDetail))
        }
    }

    private func performPreflightProbeSync(
        url: URL,
        proxyDictionary: [AnyHashable: Any]?,
        timeout: TimeInterval
    ) -> PreflightProbeOutcome {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 1.0
        config.httpAdditionalHeaders = [
            "Cache-Control": "no-cache"
        ]
        if let proxyDictionary {
            config.connectionProxyDictionary = proxyDictionary
        }

        let delegate = NoRedirectSessionDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"

        let semaphore = DispatchSemaphore(value: 0)
        let box = LockedResultBox<PreflightProbeOutcome>()

        let task = session.dataTask(with: request) { _, response, error in
            defer {
                session.finishTasksAndInvalidate()
                semaphore.signal()
            }

            if let error {
                box.set(.unreachable(String(error.localizedDescription.prefix(120))))
                return
            }

            guard let http = response as? HTTPURLResponse else {
                box.set(.unreachable("预检响应无效"))
                return
            }

            if Self.isReachablePreflightResponse(statusCode: http.statusCode, url: url) {
                box.set(.reachable)
            } else {
                box.set(.unreachable("预检返回 HTTP \(http.statusCode)"))
            }
        }
        task.resume()

        let waitResult = semaphore.wait(timeout: .now() + timeout + 1.5)
        if waitResult == .timedOut {
            task.cancel()
            session.invalidateAndCancel()
            return .unreachable("预检超时（\(Int(timeout.rounded()))s）")
        }
        return box.get() ?? .unreachable("预检未返回结果")
    }

    private func executeProcess(
        executable: String,
        arguments: [String],
        workingDirectory: String,
        environment: [String: String],
        timeout: TimeInterval
    ) throws -> ProcessResult {
        if let custom = processExecutorHandler {
            return try custom(executable, arguments, workingDirectory, environment, timeout)
        }
        return try runProcessInGroup(
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            timeout: timeout
        )
    }

    private func executePTY(
        executable: String,
        workingDirectory: String,
        environment: [String: String],
        timeout: TimeInterval
    ) throws -> String {
        if let custom = ptyExecutorHandler {
            return try custom(executable, workingDirectory, environment, timeout)
        }
        return try runInteractiveUsageViaPTY(
            executable: executable,
            workingDirectory: workingDirectory,
            environment: environment,
            timeout: timeout
        )
    }

    private func parseUsageProcessResult(_ result: ProcessResult) throws -> UsageSnapshot {
        if result.exitCode != 0 {
            if let classified = Self.classifyUsageFailure(
                exitCode: result.exitCode,
                stdout: result.stdout,
                stderr: result.stderr
            ) {
                throw classified
            }
            let detail = [result.stderr, result.stdout]
                .map { UsageParser.stripANSI($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            throw AgyRunnerError.nonZeroExit(result.exitCode, detail)
        }

        let primaryOutput = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? result.stderr
            : result.stdout

        do {
            return try UsageParser.parse(primaryOutput, now: Date())
        } catch {
            if let classified = Self.classifyUsageFailure(
                exitCode: result.exitCode,
                stdout: result.stdout,
                stderr: result.stderr
            ) {
                throw classified
            }
            throw error
        }
    }

    func fetchUsage(completion: @escaping @Sendable (Result<UsageSnapshot, Error>) -> Void) {
        stateLock.lock()
        if _isRunning {
            stateLock.unlock()
            AppLogger.shared.info("Skipped duplicate refresh because a fetch is already in progress")
            completion(.failure(AgyRunnerError.alreadyRunning))
            return
        }
        _isRunning = true
        stateLock.unlock()

        workQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self._isRunning = false
                self.stateLock.unlock()
            }

            let start = Date()
            let path = self.agyPath
            guard self.isExecutableAvailable(at: path) else {
                let err = AgyRunnerError.binaryNotFound(path)
                AppLogger.shared.error(err.localizedDescription)
                completion(.failure(err))
                return
            }

            // 1. Lightweight network preflight BEFORE spawning `agy` so offline boot/wake never triggers CLI OAuth.
            let preflightResult: Result<NetworkPreflightRoute, Error>
            if let customPreflight = self.networkPreflightHandler {
                preflightResult = customPreflight()
            } else {
                preflightResult = self.checkNetworkConnectivitySync()
            }

            let preflightRoute: NetworkPreflightRoute
            switch preflightResult {
            case .success(let route):
                preflightRoute = route
            case .failure(let error):
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                let runnerErr: Error
                if case AgyRunnerError.networkUnavailable(let detail) = error {
                    AppLogger.shared.warn(
                        "Skipped agy usage fetch because network preflight failed in \(elapsedMs)ms: \(detail ?? "unreachable")"
                    )
                    runnerErr = error
                } else {
                    AppLogger.shared.warn(
                        "Skipped agy usage fetch because network preflight failed in \(elapsedMs)ms: \(error.localizedDescription)"
                    )
                    runnerErr = AgyRunnerError.networkUnavailable(error.localizedDescription)
                }
                completion(.failure(runnerErr))
                return
            }

            let brainBaseline = self.enableBrainCleanup ? BrainCleanup.snapshotDirectoryNames() : []
            defer {
                if self.enableBrainCleanup {
                    let removed = BrainCleanup.cleanupUsageOnlyDirectories(baseline: brainBaseline)
                    if !removed.isEmpty {
                        AppLogger.shared.info("Cleaned temporary /usage brain directories: \(removed.joined(separator: ", "))")
                    }
                }
            }

            let usageEnv = self.buildEnvironment(
                disableAutoUpdate: true,
                disableBrowserLaunch: true,
                fallbackProxyURL: preflightRoute.fallbackProxyURL
            )

            // 2. Primary: lightweight non-conversation subcommand (`agy usage --json`),
            // which preserves exact `remaining_fraction` precision and never starts OAuth browser login.
            var lastError: Error
            do {
                let result = try self.executeProcess(
                    executable: path,
                    arguments: ["usage", "--json"],
                    workingDirectory: self.trustedWorkingDirectory,
                    environment: usageEnv,
                    timeout: 20.0
                )

                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                let combinedRaw = [result.stderr, result.stdout].joined(separator: "\n")

                if result.exitCode != 0 && Self.isUnsupportedUsageSubcommand(combinedRaw) {
                    AppLogger.shared.info("agy usage subcommand unavailable; retrying legacy -p \"/usage\" --output-format json")
                    let legacyResult = try self.executeProcess(
                        executable: path,
                        arguments: ["-p", "/usage", "--output-format", "json", "--print-timeout", "18s"],
                        workingDirectory: self.trustedWorkingDirectory,
                        environment: usageEnv,
                        timeout: 20.0
                    )
                    let snapshot = try self.parseUsageProcessResult(legacyResult)
                    let totalMs = Int(Date().timeIntervalSince(start) * 1000)
                    AppLogger.shared.info(
                        "Fetched usage via legacy -p json mode in \(totalMs)ms: "
                        + "gemini5h=\(UsageFormatter.formatPercent(snapshot.gemini5h?.remainingPercent, decimals: 2)) "
                        + "geminiWeekly=\(UsageFormatter.formatPercent(snapshot.geminiWeekly?.remainingPercent, decimals: 2)) "
                        + "claudeWeekly=\(UsageFormatter.formatPercent(snapshot.claudeWeekly?.remainingPercent, decimals: 2))"
                    )
                    completion(.success(snapshot))
                    return
                }

                let snapshot = try self.parseUsageProcessResult(result)
                AppLogger.shared.info(
                    "Fetched usage via `agy usage --json` in \(elapsedMs)ms: "
                    + "gemini5h=\(UsageFormatter.formatPercent(snapshot.gemini5h?.remainingPercent, decimals: 2)) "
                    + "geminiWeekly=\(UsageFormatter.formatPercent(snapshot.geminiWeekly?.remainingPercent, decimals: 2)) "
                    + "claudeWeekly=\(UsageFormatter.formatPercent(snapshot.claudeWeekly?.remainingPercent, decimals: 2))"
                )
                completion(.success(snapshot))
                return
            } catch {
                lastError = error
            }

            // 3. Strictly guard PTY fallback: NEVER launch interactive PTY on auth, network, timeout, or non-zero exit.
            guard Self.shouldAllowPTYFallback(after: lastError) else {
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                AppLogger.shared.warn(
                    "Usage fetch stopped without PTY fallback after \(elapsedMs)ms: \(lastError.localizedDescription)"
                )
                completion(.failure(lastError))
                return
            }

            AppLogger.shared.warn("Primary usage output unparseable (\(lastError.localizedDescription)); trying guarded PTY fallback.")
            do {
                let rawPTY = try self.executePTY(
                    executable: path,
                    workingDirectory: self.trustedWorkingDirectory,
                    environment: usageEnv,
                    timeout: 20.0
                )
                if Self.containsAuthenticationFailure(rawPTY) {
                    let err = AgyRunnerError.authenticationRequired(nil)
                    AppLogger.shared.warn("Aborted PTY usage fallback due to authentication prompt")
                    completion(.failure(err))
                    return
                }
                let snapshot = try UsageParser.parse(rawPTY, now: Date())
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                AppLogger.shared.info(
                    "Fetched usage via PTY fallback in \(elapsedMs)ms: "
                    + "gemini5h=\(UsageFormatter.formatPercent(snapshot.gemini5h?.remainingPercent, decimals: 2)) "
                    + "geminiWeekly=\(UsageFormatter.formatPercent(snapshot.geminiWeekly?.remainingPercent, decimals: 2))"
                )
                completion(.success(snapshot))
            } catch {
                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                AppLogger.shared.error("Usage fetch failed after \(elapsedMs)ms: \(error.localizedDescription)")
                completion(.failure(error))
            }
        }
    }

    // MARK: - Process Group Execution (Zero Zombie Guarantee)

    private func runProcessInGroup(
        executable: String,
        arguments: [String],
        workingDirectory: String,
        environment: [String: String],
        timeout: TimeInterval
    ) throws -> ProcessResult {
        var outPipe: [Int32] = [0, 0]
        var errPipe: [Int32] = [0, 0]
        guard pipe(&outPipe) == 0 else {
            throw AgyRunnerError.spawnFailed(errno)
        }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            throw AgyRunnerError.spawnFailed(errno)
        }

        // Prevent child from inheriting read ends
        _ = fcntl(outPipe[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(errPipe[0], F_SETFD, FD_CLOEXEC)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, outPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, errPipe[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, outPipe[0])
        posix_spawn_file_actions_addclose(&fileActions, outPipe[1])
        posix_spawn_file_actions_addclose(&fileActions, errPipe[0])
        posix_spawn_file_actions_addclose(&fileActions, errPipe[1])
        _ = workingDirectory.withCString { posix_spawn_file_actions_addchdir_np(&fileActions, $0) }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let argvStrings = [executable] + arguments
        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        let cArgv = argvStrings.map { strdup($0) } + [nil]
        let cEnv = envStrings.map { strdup($0) } + [nil]
        defer {
            cArgv.forEach { if let p = $0 { free(p) } }
            cEnv.forEach { if let p = $0 { free(p) } }
        }

        var pid: pid_t = 0
        let spawnStatus = posix_spawn(&pid, executable, &fileActions, &attr, cArgv, cEnv)

        // Close write ends in parent immediately
        close(outPipe[1])
        close(errPipe[1])

        guard spawnStatus == 0 else {
            close(outPipe[0])
            close(errPipe[0])
            throw AgyRunnerError.spawnFailed(spawnStatus)
        }

        let outFD = outPipe[0]
        let errFD = errPipe[0]
        var outData = Data()
        var errData = Data()
        let readGroup = DispatchGroup()

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = Self.readAll(fd: outFD)
            close(outFD)
            readGroup.leave()
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = Self.readAll(fd: errFD)
            close(errFD)
            readGroup.leave()
        }

        var timedOut = false
        let deadline = Date().addingTimeInterval(timeout)
        var waitStatus: Int32 = 0
        var reaped = false

        while Date() < deadline {
            let r = waitpid(pid, &waitStatus, WNOHANG)
            if r == pid {
                reaped = true
                break
            } else if r < 0 && errno != EINTR {
                reaped = true
                break
            }
            usleep(40_000)
        }

        if !reaped {
            timedOut = true
            Self.terminateProcessGroup(pid: pid)
            _ = waitpid(pid, &waitStatus, 0)
        }

        _ = readGroup.wait(timeout: .now() + 2.0)

        if timedOut {
            throw AgyRunnerError.timedOut(timeout)
        }

        let exitCode: Int32
        if (waitStatus & 0x7f) == 0 {
            exitCode = (waitStatus >> 8) & 0xff
        } else {
            exitCode = -(waitStatus & 0x7f)
        }

        return ProcessResult(
            exitCode: exitCode,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private func runInteractiveUsageViaPTY(
        executable: String,
        workingDirectory: String,
        environment: [String: String],
        timeout: TimeInterval
    ) throws -> String {
        var masterFD: Int32 = -1
        var slaveFD: Int32 = -1
        var ws = winsize(ws_row: 40, ws_col: 140, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&masterFD, &slaveFD, nil, nil, &ws) == 0 else {
            throw AgyRunnerError.spawnFailed(errno)
        }

        _ = fcntl(masterFD, F_SETFD, FD_CLOEXEC)
        let flags = fcntl(masterFD, F_GETFL, 0)
        _ = fcntl(masterFD, F_SETFL, flags | O_NONBLOCK)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_adddup2(&fileActions, slaveFD, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, slaveFD, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, slaveFD, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, masterFD)
        posix_spawn_file_actions_addclose(&fileActions, slaveFD)
        _ = workingDirectory.withCString { posix_spawn_file_actions_addchdir_np(&fileActions, $0) }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attr, 0)

        let cArgv = [strdup(executable), nil]
        let cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            cArgv.forEach { if let p = $0 { free(p) } }
            cEnv.forEach { if let p = $0 { free(p) } }
        }

        var pid: pid_t = 0
        let spawnStatus = posix_spawn(&pid, executable, &fileActions, &attr, cArgv, cEnv)
        close(slaveFD)

        guard spawnStatus == 0 else {
            close(masterFD)
            throw AgyRunnerError.spawnFailed(spawnStatus)
        }

        defer {
            Self.terminateProcessGroup(pid: pid)
            var st: Int32 = 0
            _ = waitpid(pid, &st, 0)
            close(masterFD)
        }

        var captured = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        var sentCommand = false
        var sawQuotaAt: Date?

        while Date() < deadline {
            let n = read(masterFD, &buffer, buffer.count)
            if n > 0 {
                captured.append(buffer, count: n)
                if let text = String(data: captured, encoding: .utf8) {
                    let clean = UsageParser.stripANSI(text)
                    if Self.containsAuthenticationFailure(clean) {
                        throw AgyRunnerError.authenticationRequired(nil)
                    }
                    if sentCommand && clean.contains("Limit Remaining") && clean.contains("Gemini") {
                        if sawQuotaAt == nil {
                            sawQuotaAt = Date()
                        }
                    }
                }
            }

            if !sentCommand && Date().timeIntervalSince(start) >= 1.8 {
                let cmd = "/usage\r"
                _ = cmd.withCString { write(masterFD, $0, strlen($0)) }
                sentCommand = true
            }

            if let seen = sawQuotaAt, Date().timeIntervalSince(seen) >= 0.8 {
                let quitCmd = "\u{03}"
                _ = quitCmd.withCString { write(masterFD, $0, strlen($0)) }
                usleep(150_000)
                break
            }

            usleep(50_000)
        }

        return String(data: captured, encoding: .utf8) ?? ""
    }

    private static func readAll(fd: Int32) -> Data {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 {
                data.append(buf, count: n)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        return data
    }

    private static func terminateProcessGroup(pid: pid_t) {
        guard pid > 0 else { return }
        _ = kill(-pid, SIGTERM)
        _ = kill(pid, SIGTERM)
        let waitDeadline = Date().addingTimeInterval(0.6)
        var st: Int32 = 0
        while Date() < waitDeadline {
            let r = waitpid(pid, &st, WNOHANG)
            if r == pid || (r < 0 && errno != EINTR) {
                return
            }
            usleep(30_000)
        }
        _ = kill(-pid, SIGKILL)
        _ = kill(pid, SIGKILL)
    }
}
