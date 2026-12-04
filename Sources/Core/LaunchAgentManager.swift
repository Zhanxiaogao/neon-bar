import Darwin
import Foundation

enum LaunchAgentManager {
    static let label = "com.yuyu.neonbar"
    static let legacyLabel = "com.yuyu.agybar"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var legacyPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(legacyLabel).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    /// Migrates legacy `com.yuyu.agybar.plist` to `com.yuyu.neonbar.plist`:
    /// boots out and removes legacy plist, then writes and enables NeonBar plist.
    @discardableResult
    static func migrateFromLegacyAgyBarIfNeeded() -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyPlistURL.path) else {
            return false
        }

        AppLogger.shared.info("Detected legacy LaunchAgent \(legacyPlistURL.path); migrating to \(label)")
        runLaunchctl(arguments: ["bootout", "gui/\(getuid())", legacyPlistURL.path])
        runLaunchctl(arguments: ["bootout", "gui/\(getuid())/\(legacyLabel)"])

        do {
            try fm.removeItem(at: legacyPlistURL)
            AppLogger.shared.info("Removed legacy LaunchAgent plist at \(legacyPlistURL.path)")
        } catch {
            AppLogger.shared.warn("Failed to remove legacy LaunchAgent plist: \(error.localizedDescription)")
        }

        return setEnabled(true)
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        let fm = FileManager.default
        if enabled {
            let dir = plistURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let executablePath = preferredExecutablePath()
                let dict: [String: Any] = [
                    "Label": label,
                    "ProgramArguments": [executablePath],
                    "RunAtLoad": true,
                    "KeepAlive": false,
                    "ProcessType": "Interactive",
                    "LimitLoadToSessionType": "Aqua"
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
                try data.write(to: plistURL, options: .atomic)
                AppLogger.shared.info("Enabled LaunchAgent at \(plistURL.path) -> \(executablePath)")
                return true
            } catch {
                AppLogger.shared.error("Failed to enable LaunchAgent: \(error.localizedDescription)")
                return false
            }
        } else {
            runLaunchctl(arguments: ["bootout", "gui/\(getuid())", plistURL.path])
            do {
                if fm.fileExists(atPath: plistURL.path) {
                    try fm.removeItem(at: plistURL)
                }
                AppLogger.shared.info("Disabled LaunchAgent at \(plistURL.path)")
                return true
            } catch {
                AppLogger.shared.error("Failed to remove LaunchAgent: \(error.localizedDescription)")
                return false
            }
        }
    }

    private static func runLaunchctl(arguments: [String]) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = arguments
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            AppLogger.shared.warn("launchctl \(arguments.joined(separator: " ")) failed: \(error.localizedDescription)")
        }
    }

    private static func preferredExecutablePath() -> String {
        let installed = "/Applications/NeonBar.app/Contents/MacOS/NeonBar"
        if FileManager.default.isExecutableFile(atPath: installed) {
            return installed
        }
        return Bundle.main.executablePath ?? installed
    }
}
