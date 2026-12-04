import Foundation

public enum BrainCleanup {
    public static var defaultBrainRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity-cli/brain", isDirectory: true)
    }

    public static func snapshotDirectoryNames(in root: URL = defaultBrainRoot) -> Set<String> {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: root.path) else {
            return []
        }
        return Set(items)
    }

    /// Strictly removes ONLY directories created after `baseline` whose
    /// `.system_generated/logs/transcript.jsonl` contains solely a single `/usage` USER_INPUT entry.
    @discardableResult
    public static func cleanupUsageOnlyDirectories(
        in root: URL = defaultBrainRoot,
        baseline: Set<String>
    ) -> [String] {
        let fm = FileManager.default
        guard let currentItems = try? fm.contentsOfDirectory(atPath: root.path) else {
            return []
        }

        var removed: [String] = []
        for name in currentItems where !baseline.contains(name) {
            // Never touch hidden directories or non-UUID names
            guard UUID(uuidString: name) != nil else { continue }

            let dirURL = root.appendingPathComponent(name, isDirectory: true)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            if isUsageOnlySessionDirectory(dirURL) {
                do {
                    try fm.removeItem(at: dirURL)
                    removed.append(name)
                } catch {
                    // Leave intact on error
                }
            }
        }
        return removed
    }

    public static func isUsageOnlySessionDirectory(_ dirURL: URL) -> Bool {
        let transcriptURL = dirURL
            .appendingPathComponent(".system_generated/logs/transcript.jsonl")

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: transcriptURL.path),
              let fileSize = attrs[.size] as? UInt64,
              fileSize > 0, fileSize < 32 * 1024 else {
            return false
        }

        guard let content = try? String(contentsOf: transcriptURL, encoding: .utf8) else {
            return false
        }

        let lines = content
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { return false }

        var userInputCount = 0
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else {
                return false
            }

            if type == "USER_INPUT" {
                userInputCount += 1
                guard userInputCount == 1 else { return false }
                guard let rawText = obj["content"] as? String,
                      isStrictlyUsageCommand(rawText) else {
                    return false
                }
            } else {
                // Any assistant turn, tool call, or other step means this is NOT an empty /usage-only directory
                return false
            }
        }

        return userInputCount == 1
    }

    public static func isStrictlyUsageCommand(_ rawContent: String) -> Bool {
        let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "/usage" {
            return true
        }
        if let start = trimmed.range(of: "<USER_REQUEST>"),
           let end = trimmed.range(of: "</USER_REQUEST>"),
           start.upperBound <= end.lowerBound {
            let inner = trimmed[start.upperBound..<end.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return inner == "/usage"
        }
        return false
    }
}
