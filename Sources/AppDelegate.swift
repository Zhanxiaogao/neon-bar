import AppKit
import Darwin

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var registry: ProviderRegistry?
    private var menuBarManager: MenuBarManager?
    private var touchBarManager: TouchBarManager?
    private var coordinator: UsageCoordinator?
    private var lockFD: Int32 = -1
    private var sigtermSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard acquireSingleInstanceLock() else {
            AppLogger.shared.info("Another NeonBar instance is already running; exiting duplicate instance.")
            AppLogger.shared.flush()
            NSApp.terminate(nil)
            return
        }

        installSignalHandlers()

        let env = ProcessInfo.processInfo.environment
        let hasDirtyEnv = env.keys.contains {
            $0.hasPrefix("ORCA_") || $0.hasPrefix("ANTIGRAVITY_") || $0 == "AGY_CLI_DISABLE_AUTO_UPDATE"
        }
        AppLogger.shared.info(
            "NeonBar launching (pid=\(ProcessInfo.processInfo.processIdentifier), ppid=\(getppid()), macOS=\(ProcessInfo.processInfo.operatingSystemVersionString), cleanEnv=\(!hasDirtyEnv))"
        )

        // Seamless migration from legacy AgyBar preferences & LaunchAgent
        SettingsStore.shared.migrateFromLegacyAgyBarIfNeeded()
        LaunchAgentManager.migrateFromLegacyAgyBarIfNeeded()

        // Extensible multi-provider registry (currently shipping with Antigravity enabled)
        let providerRegistry = ProviderRegistry(providers: [
            AntigravityProvider()
        ])

        let menuBar = MenuBarManager(registry: providerRegistry)
        let touchBar = TouchBarManager()
        touchBar.registerControlStrip()

        let coord = UsageCoordinator(registry: providerRegistry, menuBar: menuBar, touchBar: touchBar)
        self.registry = providerRegistry
        self.menuBarManager = menuBar
        self.touchBarManager = touchBar
        self.coordinator = coord

        coord.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppLogger.shared.info("NeonBar terminating")
        sigtermSource?.cancel()
        sigtermSource = nil
        coordinator?.stop()
        touchBarManager?.unregisterControlStrip()
        releaseSingleInstanceLock()
        AppLogger.shared.flush()
    }

    private func installSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            AppLogger.shared.warn("Received SIGTERM; shutting down gracefully")
            AppLogger.shared.flush()
            NSApp.terminate(nil)
        }
        source.resume()
        self.sigtermSource = source
    }

    private func acquireSingleInstanceLock() -> Bool {
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                return false
            }
        }

        let lockPath = "/tmp/com.yuyu.neonbar.instance.lock"
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        let pidStr = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = ftruncate(fd, 0)
        _ = pidStr.withCString { write(fd, $0, strlen($0)) }
        self.lockFD = fd
        return true
    }

    private func releaseSingleInstanceLock() {
        guard lockFD >= 0 else { return }
        _ = flock(lockFD, LOCK_UN)
        close(lockFD)
        lockFD = -1
    }
}
