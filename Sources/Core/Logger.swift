import Foundation

final class AppLogger: @unchecked Sendable {
    static let shared = AppLogger()

    private let queue = DispatchQueue(label: "com.yuyu.neonbar.logger", qos: .utility)
    private let logURL: URL
    private let maxBytes: UInt64 = 5 * 1024 * 1024

    private init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let logsDir = home.appendingPathComponent("Library/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        self.logURL = logsDir.appendingPathComponent("NeonBar.log")
    }

    var logFilePath: String {
        logURL.path
    }

    func log(_ message: String, level: String = "INFO") {
        let now = Date()
        let line = "[\(Self.formatTimestamp(now))] [\(level)] \(message)\n"
        queue.async { [logURL, maxBytes] in
            Self.append(line: line, to: logURL, maxBytes: maxBytes)
        }
    }

    func info(_ message: String) { log(message, level: "INFO") }
    func warn(_ message: String) { log(message, level: "WARN") }
    func error(_ message: String) { log(message, level: "ERROR") }

    func flush() {
        queue.sync {}
    }

    private static func formatTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f.string(from: date)
    }

    private static func append(line: String, to url: URL, maxBytes: UInt64) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? UInt64,
           size > maxBytes {
            let backup = url.deletingPathExtension().appendingPathExtension("old.log")
            try? fm.removeItem(at: backup)
            try? fm.moveItem(at: url, to: backup)
        }

        guard let data = line.data(using: .utf8) else { return }
        if fm.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}
