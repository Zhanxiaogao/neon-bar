import Darwin
import Foundation

enum AgyRunnerError: Error, LocalizedError {
    case binaryNotFound(String)
    case alreadyRunning
    case spawnFailed(Int32)
    case timedOut(TimeInterval)
    case nonZeroExit(Int32, String)

    var errorDescription: String? {
        switch self {
        case .binaryNotFound(let path):
            return "未找到 agy 可执行文件：\(path)"
        case .alreadyRunning:
            return "已有刷新任务正在执行"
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

final class AgyRunner: @unchecked Sendable {
    static let shared = AgyRunner()

    private let stateLock = NSLock()
    private var _isRunning = false
    private var _cachedVersion: String?
    private let workQueue = DispatchQueue(label: "com.yuyu.neonbar.runner", qos: .userInitiated)
    private let versionQueue = DispatchQueue(label: "com.yuyu.neonbar.version", qos: .userInitiated)

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isRunning
    }

    var agyPath: String {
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
            guard FileManager.default.isExecutableFile(atPath: path) else {
                let err = AgyRunnerError.binaryNotFound(path)
                AppLogger.shared.error(err.localizedDescription)
                completion(.failure(err))
                return
            }

            let brainBaseline = BrainCleanup.snapshotDirectoryNames()
            defer {
                let removed = BrainCleanup.cleanupUsageOnlyDirectories(baseline: brainBaseline)
                if !removed.isEmpty {
                    AppLogger.shared.info("Cleaned temporary /usage brain directories: \(removed.joined(separator: ", "))")
                }
            }

            // Primary: official non-persisting JSON print mode (`agy -p "/usage" --output-format json`)
            do {
                let result = try self.runProcessInGroup(
                    executable: path,
                    arguments: ["-p", "/usage", "--output-format", "json", "--print-timeout", "18s"],
                    workingDirectory: self.trustedWorkingDirectory,
                    environment: self.buildEnvironment(disableAutoUpdate: true),
                    timeout: 20.0
                )

                let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
                if result.exitCode != 0 {
                    AppLogger.shared.warn("agy -p json exited with \(result.exitCode) in \(elapsedMs)ms; attempting fallback parse or PTY")
                }

                let combined = result.stdout.isEmpty ? result.stderr : result.stdout
                let snapshot = try UsageParser.parse(combined, now: Date())
                AppLogger.shared.info(
                    "Fetched usage via json mode in \(elapsedMs)ms: "
                    + "gemini5h=\(UsageFormatter.formatPercent(snapshot.gemini5h?.remainingPercent, decimals: 2)) "
                    + "geminiWeekly=\(UsageFormatter.formatPercent(snapshot.geminiWeekly?.remainingPercent, decimals: 2)) "
                    + "claudeWeekly=\(UsageFormatter.formatPercent(snapshot.claudeWeekly?.remainingPercent, decimals: 2))"
                )
                completion(.success(snapshot))
                return
            } catch {
                AppLogger.shared.warn("Primary agy json fetch failed: \(error.localizedDescription). Trying PTY fallback.")
            }

            // Fallback: interactive PTY `/usage`
            do {
                let rawPTY = try self.runInteractiveUsageViaPTY(
                    executable: path,
                    workingDirectory: self.trustedWorkingDirectory,
                    environment: self.buildEnvironment(disableAutoUpdate: true),
                    timeout: 20.0
                )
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

    private struct ProcessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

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
