import AppKit
import Foundation

// Comprehensive zero-dependency test runner for NeonBar:
// Covers UsageParser, BrainCleanup, CLIUpdateParser, ProviderRegistry (ordering,
// drag moveProvider, persistence, newly-registered provider merge, primaryProvider
// driving Touch Bar & Menu Bar summaries), and ProviderGroupBar drag-slot math.

@MainActor
final class StubContentVC: NSViewController, ProviderContentViewController {
    var onPreferredSizeChanged: (() -> Void)?
    var layoutDiagnosticsSummary: String { "stub" }
    func reloadFromProvider(now: Date) {}
}

@MainActor
final class MockUsageProvider: UsageProvider {
    let id: String
    let displayName: String
    let productIconName: String
    let subtitle: String
    let supportsCLIUpdate: Bool

    var isRefreshing: Bool = false
    var lastUpdatedAt: Date? = Date()
    var lastErrorMessage: String? = nil
    var primaryPercent: Double?
    var primaryCountdown: String?
    var pillTag: String
    var onStateChanged: (() -> Void)?

    init(
        id: String,
        displayName: String,
        productIconName: String,
        pillTag: String = "5h",
        primaryPercent: Double?,
        primaryCountdown: String? = "2h 10m",
        supportsCLIUpdate: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.productIconName = productIconName
        self.subtitle = displayName
        self.pillTag = pillTag
        self.primaryPercent = primaryPercent
        self.primaryCountdown = primaryCountdown
        self.supportsCLIUpdate = supportsCLIUpdate
    }

    func refresh(reason: String) {}

    func makeSummary(now: Date) -> ProviderSummary {
        let tone = primaryPercent.map { QuotaTone.from(percent: $0) } ?? .normal
        return ProviderSummary(
            providerID: id,
            providerName: displayName,
            productIconName: productIconName,
            pillTag: pillTag,
            primaryPercent: primaryPercent,
            primaryCountdown: primaryCountdown,
            tone: tone,
            isRefreshing: isRefreshing,
            expandedCards: [
                ProviderExpandedCardSummary(
                    iconName: "sparkles",
                    label: pillTag,
                    percent: primaryPercent,
                    countdown: primaryCountdown,
                    style: .primaryTone(tone)
                )
            ],
            secondaryChip: nil
        )
    }

    func makeContentViewController() -> any ProviderContentViewController {
        StubContentVC()
    }
}

@main
enum NeonBarTestsRunner {
    static var passed = 0
    static var failed = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL [\(file):\(line)] \(message)\n", stderr)
        }
    }

    static func expectApprox(_ a: Double?, _ b: Double, tol: Double = 0.01, _ message: String, file: StaticString = #file, line: UInt = #line) {
        guard let a else {
            failed += 1
            fputs("FAIL [\(file):\(line)] \(message) (got nil, expected \(b))\n", stderr)
            return
        }
        if abs(a - b) <= tol {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL [\(file):\(line)] \(message) (got \(a), expected \(b))\n", stderr)
        }
    }

    static func main() {
        MainActor.assumeIsolated {
            runAllTests()
        }
        print("NeonBarTests summary: \(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }

    @MainActor
    static func runAllTests() {
        let fixedNow = UsageParser.parseDate("2026-12-01T03:36:00Z")!

        // 1. Real agy -p "/usage" --output-format json payload
        let realJSON = """
        {"conversation_id":"","status":"SUCCESS","response":"Gemini Models\\tWeekly Limit Remaining\\t62%\\t2026-12-03T07:01:51Z\\nGemini Models\\tFive Hour Limit Remaining\\t90%\\t2026-12-01T06:31:45Z\\nClaude and GPT models\\tWeekly Limit Remaining\\t0%\\t2026-12-03T05:46:12Z\\nClaude and GPT models\\tFive Hour Limit Remaining\\tdisabled\\t\\n","duration_seconds":0,"num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","name":"Weekly Limit Remaining","description":"You have used some of your weekly limit, it will fully refresh in 2 days, 3 hours.","window":"weekly","remaining_fraction":0.6234279274940491,"reset_time":"2026-12-03T07:01:51Z"},{"id":"gemini-5h","name":"Five Hour Limit Remaining","description":"You have used some of your 5-hour limit, it will fully refresh in 2 hours, 55 minutes.","window":"5h","remaining_fraction":0.8995453715324402,"reset_time":"2026-12-01T06:31:45Z"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","description":"You have hit your weekly limit, it refreshes in 2 days, 2 hours.","window":"weekly","remaining_fraction":0,"reset_time":"2026-12-03T05:46:12Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","disabled":true,"remaining_fraction":1}]}]}}}
        """
        do {
            let snap = try UsageParser.parse(realJSON, now: fixedNow)
            expect(snap.source == "json", "JSON source detected")
            expectApprox(snap.gemini5h?.remainingPercent, 89.95, "Gemini 5h percent from JSON")
            expectApprox(snap.geminiWeekly?.remainingPercent, 62.34, "Gemini weekly percent from JSON")
            expectApprox(snap.claudeWeekly?.remainingPercent, 0.0, "Claude weekly percent from JSON")
            expect(snap.claude5h?.isDisabled == true, "Claude 5h disabled flag preserved")
            expect(!snap.hasVisibleClaude5h, "Disabled Claude 5h should not be visible")
            expect(snap.primaryTone == .normal, "89.95% is normal tone")
            expect(snap.gemini5h?.countdownText(now: fixedNow, compact: false) == "2h 55m", "Gemini 5h exact countdown")
            expect(snap.geminiWeekly?.countdownText(now: fixedNow, compact: true) == "2d 3h", "Gemini weekly compact countdown")
            expect(snap.geminiWeekly?.countdownText(now: fixedNow, compact: false) == "2d 3h 25m", "Gemini weekly full countdown")
        } catch {
            expect(false, "Unexpected error parsing real JSON: \(error)")
        }

        // 2. Real agy -p "/usage" plain text output
        let realPlainText = """
        Quota:
        Gemini Models          Weekly Limit Remaining     62%       2026-12-03 15:01 CST
        Gemini Models          Five Hour Limit Remaining  90%       2026-12-01 14:31 CST
        Claude and GPT models  Weekly Limit Remaining     0%        2026-12-03 13:46 CST
        Claude and GPT models  Five Hour Limit Remaining  disabled
        """
        do {
            let snap = try UsageParser.parse(realPlainText, now: fixedNow)
            expect(snap.source == "text", "Plain text source detected")
            expectApprox(snap.gemini5h?.remainingPercent, 90.0, "Plain text Gemini 5h")
            expectApprox(snap.geminiWeekly?.remainingPercent, 62.0, "Plain text Gemini weekly")
            expectApprox(snap.claudeWeekly?.remainingPercent, 0.0, "Plain text Claude weekly")
            expect(snap.claude5h?.isDisabled == true, "Plain text Claude 5h disabled")
            expect(snap.gemini5h?.resetTime != nil, "Plain text CST date parsed")
        } catch {
            expect(false, "Unexpected error parsing plain text: \(error)")
        }

        // 3. ANSI colored output with decimals + enabled Claude 5h
        let ansiOutput = """
        \u{001B}[1;35mGemini Models\u{001B}[0m
          \u{001B}[32mFive Hour Limit Remaining\u{001B}[0m   \u{001B}[1m18.42%\u{001B}[0m  resets in 1h 12m
          \u{001B}[36mWeekly Limit Remaining\u{001B}[0m      \u{001B}[1m34.50%\u{001B}[0m  resets in 2d 1h
        \u{001B}[1;35mClaude and GPT models\u{001B}[0m
          Five Hour Limit Remaining   45.25%  resets in 3h 10m
          Weekly Limit Remaining      12.00%  resets in 1d 22h
        """
        do {
            let snap = try UsageParser.parse(ansiOutput, now: fixedNow)
            expectApprox(snap.gemini5h?.remainingPercent, 18.42, "ANSI Gemini 5h decimal")
            expect(snap.primaryTone == .warn, "18.42% is warn tone")
            expect(snap.gemini5h?.countdownText(now: fixedNow) == "1h 12m", "ANSI fallback countdown")
            expect(snap.hasVisibleClaude5h, "Enabled Claude 5h is visible")
            expectApprox(snap.claude5h?.remainingPercent, 45.25, "ANSI Claude 5h decimal")
            expectApprox(snap.claudeWeekly?.remainingPercent, 12.0, "ANSI Claude weekly decimal")
        } catch {
            expect(false, "Unexpected error parsing ANSI text: \(error)")
        }

        // 4. Empty output
        do {
            _ = try UsageParser.parse("   \u{001B}[0m \n\t ", now: fixedNow)
            expect(false, "Empty output should throw")
        } catch let err as UsageParseError {
            expect(err == .emptyOutput, "Empty output throws .emptyOutput")
        } catch {
            expect(false, "Wrong error type for empty output: \(error)")
        }

        // 5. Partial missing data (only Gemini 5h present, danger tone < 15%)
        let partialOutput = """
        Gemini Models  Five Hour Limit Remaining  4.20%  2026-12-01T04:04:00Z
        """
        do {
            let snap = try UsageParser.parse(partialOutput, now: fixedNow)
            expectApprox(snap.gemini5h?.remainingPercent, 4.20, "Partial Gemini 5h")
            expect(snap.geminiWeekly == nil, "Partial missing Gemini weekly is nil")
            expect(snap.claudeWeekly == nil, "Partial missing Claude weekly is nil")
            expect(snap.primaryTone == .danger, "4.20% is danger tone")
            expect(snap.gemini5h?.countdownText(now: fixedNow) == "28m", "28m countdown")
        } catch {
            expect(false, "Partial data should parse gracefully: \(error)")
        }

        // 6. Malformed / unrelated output
        do {
            _ = try UsageParser.parse("Error: proxy connection refused", now: fixedNow)
            expect(false, "Unrelated output should throw")
        } catch let err as UsageParseError {
            expect(err == .noQuotaDataFound, "Unrelated output throws .noQuotaDataFound")
        } catch {
            expect(false, "Wrong error type for unrelated output: \(error)")
        }

        // 7. Tone boundary checks
        expect(QuotaTone.from(percent: 30.1) == .normal, "> 30% is normal")
        expect(QuotaTone.from(percent: 30.0) == .warn, "30.0% is warn")
        expect(QuotaTone.from(percent: 15.0) == .warn, "15.0% is warn")
        expect(QuotaTone.from(percent: 14.99) == .danger, "< 15% is danger")

        // 8. BrainCleanup strict safety verification
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("neonbar-brain-test-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        func writeTranscript(dirName: String, content: String) {
            let logs = tmpRoot.appendingPathComponent("\(dirName)/.system_generated/logs", isDirectory: true)
            try! fm.createDirectory(at: logs, withIntermediateDirectories: true)
            try! content.write(to: logs.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)
        }

        let existingUsageUUID = UUID().uuidString.lowercased()
        writeTranscript(
            dirName: existingUsageUUID,
            content: "{\"step_index\":0,\"type\":\"USER_INPUT\",\"content\":\"<USER_REQUEST>\\n/usage\\n</USER_REQUEST>\"}\n"
        )

        let baseline = BrainCleanup.snapshotDirectoryNames(in: tmpRoot)

        let newUsageUUID = UUID().uuidString.lowercased()
        writeTranscript(
            dirName: newUsageUUID,
            content: "{\"step_index\":0,\"type\":\"USER_INPUT\",\"content\":\"<USER_REQUEST>\\n/usage\\n</USER_REQUEST>\\n<ADDITIONAL_METADATA>...</ADDITIONAL_METADATA>\"}\n"
        )

        let newRealChatUUID = UUID().uuidString.lowercased()
        writeTranscript(
            dirName: newRealChatUUID,
            content: "{\"step_index\":0,\"type\":\"USER_INPUT\",\"content\":\"<USER_REQUEST>\\nHelp me debug Swift\\n</USER_REQUEST>\"}\n"
        )

        let newMultiTurnUUID = UUID().uuidString.lowercased()
        writeTranscript(
            dirName: newMultiTurnUUID,
            content: "{\"step_index\":0,\"type\":\"USER_INPUT\",\"content\":\"/usage\"}\n{\"step_index\":1,\"type\":\"ASSISTANT\",\"content\":\"Quota\"}\n"
        )

        let removed = BrainCleanup.cleanupUsageOnlyDirectories(in: tmpRoot, baseline: baseline)
        expect(removed == [newUsageUUID], "Only newly created single-/usage dir removed; got \(removed)")
        expect(fm.fileExists(atPath: tmpRoot.appendingPathComponent(existingUsageUUID).path), "Pre-existing baseline dir untouched")
        expect(fm.fileExists(atPath: tmpRoot.appendingPathComponent(newRealChatUUID).path), "New real user chat untouched")
        expect(fm.fileExists(atPath: tmpRoot.appendingPathComponent(newMultiTurnUUID).path), "New multi-turn chat untouched")
        expect(!fm.fileExists(atPath: tmpRoot.appendingPathComponent(newUsageUUID).path), "Temporary /usage dir removed")

        // 9. CLIUpdateParser tests (remote manifest parsing, SemVer evaluation, proxy parsing, update output)
        expect(CLIUpdateParser.compareSemver("1.5.21", "v1.5.20") == 1, "1.5.21 > v1.5.20")
        expect(CLIUpdateParser.compareSemver("1.5.24", "1.5.9") == 1, "1.5.24 > 1.5.9 numeric patch")
        expect(CLIUpdateParser.compareSemver("1.6.0", "1.5.99") == 1, "1.6.0 > 1.5.99 minor bump")
        expect(CLIUpdateParser.compareSemver("v1.5.20", "1.5.20") == 0, "v1.5.20 == 1.5.20")
        expect(CLIUpdateParser.compareSemver("1.5.19", "1.5.20") == -1, "1.5.19 < 1.5.20")

        expect(
            CLIUpdateParser.manifestURL(arch: "amd64")?.absoluteString
                == "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_amd64.json",
            "Official amd64 manifest URL constructed accurately"
        )
        expect(
            CLIUpdateParser.manifestURL(arch: "arm64")?.absoluteString
                == "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/darwin_arm64.json",
            "Official arm64 manifest URL constructed accurately"
        )

        let validManifestData = Data("""
        {
          "version": "1.5.25",
          "url": "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.5.25/darwin-x64/cli_mac_x64.tar.gz",
          "sha512": "abc123"
        }
        """.utf8)
        do {
            let parsedRemote = try CLIUpdateParser.parseRemoteManifestVersion(from: validManifestData)
            expect(parsedRemote == "v1.5.25", "Valid manifest JSON parses normalized v1.5.25")
        } catch {
            expect(false, "Valid manifest JSON should parse cleanly: \(error)")
        }

        do {
            _ = try CLIUpdateParser.parseRemoteManifestVersion(from: Data("{\"version\":\"not-a-version\"}".utf8))
            expect(false, "Invalid SemVer in manifest should throw")
        } catch let err as CLIUpdateCheckError {
            expect(err == .invalidVersion("not-a-version"), "Malformed version throws .invalidVersion")
        } catch {
            expect(false, "Unexpected error type for malformed version: \(error)")
        }

        do {
            _ = try CLIUpdateParser.parseRemoteManifestVersion(from: Data("<html>502</html>".utf8))
            expect(false, "Non-JSON manifest payload should throw")
        } catch let err as CLIUpdateCheckError {
            expect(err == .invalidManifestPayload, "Non-JSON manifest throws .invalidManifestPayload")
        } catch {
            expect(false, "Unexpected error type for non-JSON manifest: \(error)")
        }

        let evalNewer = CLIUpdateParser.evaluateRemoteVersion(currentVersion: "v1.5.24", remoteVersion: "1.5.25")
        expect(evalNewer == .updateAvailable(latestVersion: "v1.5.25", message: "发现新版本 v1.5.25"), "remote > current yields .updateAvailable")
        expect(evalNewer.isHighlighted, "updateAvailable state is highlighted")
        expect(evalNewer.showsInstallButton && evalNewer.canTriggerInstall, "updateAvailable enables install button")
        expect(!evalNewer.canTriggerCheck, "updateAvailable does not route through check button")
        expect(evalNewer.badgeTitle == "立即更新 v1.5.25", "updateAvailable button displays 立即更新 + version")

        let evalSame = CLIUpdateParser.evaluateRemoteVersion(currentVersion: "v1.5.24", remoteVersion: "1.5.24")
        expect(evalSame == .upToDate(version: "v1.5.24"), "remote == current yields .upToDate")
        expect(!evalSame.showsInstallButton && !evalSame.canTriggerInstall, "upToDate never enables install action")
        expect(evalSame.canTriggerCheck, "upToDate allows read-only check action")

        let evalOlder = CLIUpdateParser.evaluateRemoteVersion(currentVersion: "v1.5.25", remoteVersion: "1.5.24")
        expect(evalOlder == .upToDate(version: "v1.5.25"), "remote < current stays .upToDate")

        let evalUnknownLocal = CLIUpdateParser.evaluateRemoteVersion(currentVersion: "CLI", remoteVersion: "1.5.25")
        expect(evalUnknownLocal == .unknown, "Unknown local version does not fabricate updateAvailable or upToDate")

        let proxyDict = CLIUpdateParser.proxyDictionary(fromEnvironment: ["HTTPS_PROXY": "http://127.0.0.1:7890"])
        expect(proxyDict?[kCFNetworkProxiesHTTPSProxy as String] as? String == "127.0.0.1", "HTTPS_PROXY host parsed")
        expect(proxyDict?[kCFNetworkProxiesHTTPSPort as String] as? Int == 7890, "HTTPS_PROXY port parsed")
        expect(CLIUpdateParser.proxyDictionary(fromEnvironment: [:]) == nil, "Empty environment yields nil proxy dictionary")

        let out1 = CLIUpdateParser.parseUpdateOutput(
            stdout: "⟳ Checking for updates... (current version 1.5.24)\n✓ You are already on the latest version.\n",
            stderr: "",
            exitCode: 0,
            previousVersion: "v1.5.24",
            currentVersionAfterRun: "v1.5.24"
        )
        expect(out1 == .upToDate(version: "v1.5.24"), "agy update already-latest output parsed")

        let out2 = CLIUpdateParser.parseUpdateOutput(
            stdout: "✓ Update successful! Please restart agy.\n",
            stderr: "",
            exitCode: 0,
            previousVersion: "v1.5.24",
            currentVersionAfterRun: "v1.5.25"
        )
        if case .updated(let nv, _) = out2 {
            expect(nv == "v1.5.25", "agy update upgraded version captured")
        } else {
            expect(false, "Expected .updated state, got \(out2)")
        }

        let out3 = CLIUpdateParser.parseUpdateOutput(
            stdout: "",
            stderr: "Error: proxy connection refused\n",
            exitCode: 1,
            previousVersion: "v1.5.24",
            currentVersionAfterRun: "v1.5.24",
            targetLatestVersion: "v1.5.25"
        )
        expect(
            out3 == .updateFailed(reason: "Error: proxy connection refused", latestVersion: "v1.5.25"),
            "agy update failure output parsed into .updateFailed"
        )
        expect(out3.showsInstallButton && out3.canTriggerInstall, "updateFailed allows manual retry of install")

        // 10. ProviderRegistry tests: single provider safety, drag reordering, persistence,
        // newly-registered provider append merge, and primaryProvider -> Touch Bar / Menu Bar summary mapping
        let suiteName = "com.yuyu.neonbar.tests.\(UUID().uuidString)"
        let testDefaults = UserDefaults(suiteName: suiteName)!
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let pAgy = MockUsageProvider(
            id: "antigravity",
            displayName: "Antigravity",
            productIconName: "agy_glyph_128.png",
            primaryPercent: 83.55,
            primaryCountdown: "2h 18m",
            supportsCLIUpdate: true
        )
        let pCodex = MockUsageProvider(
            id: "codex",
            displayName: "Codex",
            productIconName: "sparkles.svg",
            primaryPercent: 24.40,
            primaryCountdown: "3h 45m"
        )
        let pClaude = MockUsageProvider(
            id: "claude-code",
            displayName: "Claude Code",
            productIconName: "anthropic.svg",
            primaryPercent: 11.20,
            primaryCountdown: "45m"
        )

        // 10a. Single-provider mode (current shipping state)
        let singleReg = ProviderRegistry(providers: [pAgy], defaults: testDefaults)
        expect(singleReg.orderedProviders.map(\.id) == ["antigravity"], "Single provider registered")
        expect(singleReg.primaryProvider?.id == "antigravity", "Single provider is primary")
        expect(!singleReg.moveProvider(fromIndex: 0, toIndex: 0), "Single provider move(0->0) is safe no-op")
        expect(!singleReg.moveProvider(fromIndex: 0, toIndex: 2), "Out-of-bounds move is safe no-op")
        expect(singleReg.primarySummary(now: fixedNow)?.productIconName == "agy_glyph_128.png", "Single provider drives primary icon")
        expectApprox(singleReg.primarySummary(now: fixedNow)?.primaryPercent, 83.55, "Single provider drives primary percent")

        // 10b. Multi-provider drag reorder (`moveProvider`) + primaryProvider summary linkage + persistence
        var orderCallbacks = 0
        let multiReg = ProviderRegistry(providers: [pAgy, pCodex], defaults: testDefaults)
        multiReg.onOrderChanged = { orderCallbacks += 1 }
        expect(multiReg.orderedProviders.map(\.id) == ["antigravity", "codex"], "Initial multi-provider order appends new codex")
        expect(multiReg.primarySummary(now: fixedNow)?.providerID == "antigravity", "Before drag, antigravity drives Touch Bar/Menu Bar")

        let moved = multiReg.moveProvider(fromIndex: 1, toIndex: 0)
        expect(moved, "Dragging codex to index 0 succeeds")
        expect(orderCallbacks == 1, "onOrderChanged fired once")
        expect(multiReg.orderedProviders.map(\.id) == ["codex", "antigravity"], "Order updated to [codex, antigravity]")
        expect(multiReg.primaryProvider?.id == "codex", "primaryProvider switched to codex")

        let primaryAfterDrag = multiReg.primarySummary(now: fixedNow)
        expect(primaryAfterDrag?.providerID == "codex", "Touch Bar/Menu Bar summary switched to codex")
        expect(primaryAfterDrag?.productIconName == "sparkles.svg", "Touch Bar/Menu Bar icon switched to codex icon")
        expectApprox(primaryAfterDrag?.primaryPercent, 24.40, "Touch Bar/Menu Bar percent switched to codex 24.40%")
        expect(primaryAfterDrag?.tone == .warn, "Touch Bar/Menu Bar tone reflects codex warn tone (24.40%)")

        // 10c. Persistence & newly-registered provider append merge across restart
        let restartedReg = ProviderRegistry(providers: [pAgy, pCodex, pClaude], defaults: testDefaults)
        expect(
            restartedReg.orderedProviders.map(\.id) == ["codex", "antigravity", "claude-code"],
            "Persisted order restored and newly-registered claude-code appended at end"
        )
        expect(restartedReg.primaryProvider?.id == "codex", "Persisted primaryProvider remains codex")

        // 10d. Reorder programmatically to put claude-code first -> danger tone drives Touch Bar/Menu Bar
        restartedReg.reorderProviders(["claude-code", "stale-removed-id", "antigravity", "codex"])
        expect(
            restartedReg.orderedProviders.map(\.id) == ["claude-code", "antigravity", "codex"],
            "reorderProviders prunes unknown IDs and updates order"
        )
        let claudePrimary = restartedReg.primarySummary(now: fixedNow)
        expect(claudePrimary?.providerID == "claude-code", "claude-code now drives Touch Bar/Menu Bar")
        expect(claudePrimary?.tone == .danger, "11.20% maps to danger tone on primary summary")

        // 10e. Selected provider persistence & fallback
        expect(restartedReg.selectProvider(id: "codex"), "selectProvider switches to codex")
        expect(restartedReg.selectedProvider?.id == "codex", "selectedProvider is codex while primary is claude-code")
        expect(restartedReg.selectProvider(id: "antigravity"), "selectProvider switches back to antigravity")
        expect(restartedReg.selectedProvider?.id == "antigravity", "selectedProvider is antigravity while primary is claude-code")
        let restartedWithSelection = ProviderRegistry(providers: [pAgy, pCodex, pClaude], defaults: testDefaults)
        expect(restartedWithSelection.selectedProviderID == "antigravity", "selectedProviderID persisted across restart")

        let fallbackReg = ProviderRegistry(providers: [pCodex, pClaude], defaults: testDefaults)
        expect(fallbackReg.selectedProviderID == "claude-code", "When previous selectedProvider is removed, falls back to primaryProvider")
        expect(fallbackReg.orderedProviders.map(\.id) == ["claude-code", "codex"], "Removed antigravity pruned cleanly from order")

        // 11. ProviderGroupBar horizontal drag-slot calculation tests
        let barBounds = CGRect(x: 0, y: 0, width: 328, height: 34)
        let slots3 = ProviderGroupBar.slotFrames(count: 3, in: barBounds, inset: 3, spacing: 4)
        expect(slots3.count == 3, "3 equal slots generated")
        expect(ProviderGroupBar.targetIndex(forDragCenterX: slots3[0].midX, slotFrames: slots3) == 0, "Left slot maps to index 0")
        expect(ProviderGroupBar.targetIndex(forDragCenterX: slots3[1].midX, slotFrames: slots3) == 1, "Middle slot maps to index 1")
        expect(ProviderGroupBar.targetIndex(forDragCenterX: slots3[2].midX, slotFrames: slots3) == 2, "Right slot maps to index 2")
        expect(ProviderGroupBar.targetIndex(forDragCenterX: 10, slotFrames: slots3) == 0, "Far-left drag clamps to index 0")
        expect(ProviderGroupBar.targetIndex(forDragCenterX: 320, slotFrames: slots3) == 2, "Far-right drag clamps to index 2")

        // 12. FloatingPanelPositioner tests: centering, edge clamping, multi-display, and top-anchored resize
        let mainVisible = NSRect(x: 0, y: 0, width: 1440, height: 875)
        let panelSize = NSSize(width: 356, height: 454)

        // 12a. Standard centered below status item (top edge = anchorMinY - 6)
        let centerAnchor = NSRect(x: 1000, y: 875, width: 60, height: 25)
        let centeredFrame = FloatingPanelPositioner.panelFrame(
            anchorRect: centerAnchor,
            panelSize: panelSize,
            visibleFrame: mainVisible
        )
        expectApprox(Double(centeredFrame.midX), Double(centerAnchor.midX), "Panel horizontally centered on anchorMidX")
        expectApprox(Double(centeredFrame.maxY), Double(centerAnchor.minY - 6), "Panel top edge is 6pt below menu bar")
        expectApprox(Double(centeredFrame.origin.y), Double(centerAnchor.minY - 6 - panelSize.height), "Panel origin.y matches top edge - height")

        // 12b. Right-edge clamp (preserves 8pt right safety margin)
        let rightEdgeAnchor = NSRect(x: 1380, y: 875, width: 52, height: 25)
        let rightClamped = FloatingPanelPositioner.panelFrame(
            anchorRect: rightEdgeAnchor,
            panelSize: panelSize,
            visibleFrame: mainVisible
        )
        expectApprox(Double(rightClamped.maxX), Double(mainVisible.maxX - 8), "Right-edge panel clamped with 8pt margin")
        expectApprox(Double(rightClamped.maxY), Double(rightEdgeAnchor.minY - 6), "Right-edge panel top edge preserved")

        // 12c. Left-edge clamp (e.g. Dock on left or offset visibleFrame)
        let offsetVisible = NSRect(x: 80, y: 0, width: 1360, height: 875)
        let leftEdgeAnchor = NSRect(x: 90, y: 875, width: 48, height: 25)
        let leftClamped = FloatingPanelPositioner.panelFrame(
            anchorRect: leftEdgeAnchor,
            panelSize: panelSize,
            visibleFrame: offsetVisible
        )
        expectApprox(Double(leftClamped.minX), Double(offsetVisible.minX + 8), "Left-edge panel clamped with 8pt margin")

        // 12d. Secondary monitor with negative X coordinates
        let leftDisplayVisible = NSRect(x: -1920, y: 0, width: 1920, height: 1055)
        let negAnchor = NSRect(x: -56, y: 1055, width: 48, height: 25)
        let negClamped = FloatingPanelPositioner.panelFrame(
            anchorRect: negAnchor,
            panelSize: panelSize,
            visibleFrame: leftDisplayVisible
        )
        expectApprox(Double(negClamped.maxX), Double(leftDisplayVisible.maxX - 8), "Negative-X display clamps right edge cleanly")
        expectApprox(Double(negClamped.maxY), Double(negAnchor.minY - 6), "Negative-X display top edge preserved")

        // 12e. Top-anchored dynamic height expansion (454 -> 487pt) keeps maxY strictly unchanged
        let expandedSize = NSSize(width: 356, height: 487)
        let expandedFrame = FloatingPanelPositioner.resizedFrame(
            anchoringTopOf: rightClamped,
            toSize: expandedSize,
            within: mainVisible
        )
        expectApprox(Double(expandedFrame.maxY), Double(rightClamped.maxY), "Expanded panel keeps maxY anchored")
        expectApprox(Double(expandedFrame.origin.y), Double(rightClamped.maxY - expandedSize.height), "Expanded origin.y = oldMaxY - newHeight")
        expectApprox(Double(expandedFrame.origin.x), Double(rightClamped.origin.x), "Expanded panel preserves origin.x")

        // 12f. Top-anchored dynamic height shrink (487 -> 454pt) returns to exact original frame
        let shrunkFrame = FloatingPanelPositioner.resizedFrame(
            anchoringTopOf: expandedFrame,
            toSize: panelSize,
            within: mainVisible
        )
        expectApprox(Double(shrunkFrame.maxY), Double(rightClamped.maxY), "Shrunk panel keeps maxY anchored")
        expectApprox(Double(shrunkFrame.origin.y), Double(rightClamped.origin.y), "Shrunk panel restores exact original origin.y")

        // 12g. Dynamic width+height resize near right edge stays clamped and top-anchored
        let widerFrame = FloatingPanelPositioner.resizedFrame(
            anchoringTopOf: rightClamped,
            toSize: NSSize(width: 400, height: 500),
            within: mainVisible
        )
        expectApprox(Double(widerFrame.maxX), Double(mainVisible.maxX - 8), "Wider resized panel re-clamped to right 8pt margin")
        expectApprox(Double(widerFrame.maxY), Double(rightClamped.maxY), "Wider resized panel keeps maxY anchored")

        // 12h. Ultra-narrow screen fallback centers safely without inverting bounds
        let narrowVisible = NSRect(x: 0, y: 0, width: 320, height: 800)
        let narrowFrame = FloatingPanelPositioner.panelFrame(
            anchorRect: NSRect(x: 260, y: 800, width: 40, height: 25),
            panelSize: panelSize,
            visibleFrame: narrowVisible
        )
        expectApprox(Double(narrowFrame.midX), Double(narrowVisible.midX), "Ultra-narrow screen centers panel safely")
        expectApprox(Double(narrowFrame.maxY), Double(800 - 6), "Ultra-narrow screen preserves top gap")

        // 13. AntigravityProvider refresh(reason:) automatic CLI version sync & log deduplication
        runAntigravityProviderVersionSyncTests(tmpRoot: tmpRoot, fixedNow: fixedNow)

        // 14. AgyRunner.buildEnvironment(disableAutoUpdate:) auto-update isolation tests
        runAgyRunnerEnvironmentTests()

        // 15. Refresh countdown formatting, epoch-zero handling & card header layout tests
        runCountdownAndCardLayoutTests(fixedNow: fixedNow)
    }

    @MainActor
    static func runAntigravityProviderVersionSyncTests(tmpRoot: URL, fixedNow: Date) {
        let dummySnapshot = UsageSnapshot(
            gemini5h: QuotaBucket(
                id: "gemini-5h",
                name: "Five Hour Limit Remaining",
                window: .fiveHour,
                remainingPercent: 88.0,
                resetTime: nil,
                fallbackCountdown: "2h",
                isDisabled: false
            ),
            geminiWeekly: nil,
            claudeWeekly: nil,
            claude5h: nil,
            fetchedAt: fixedNow,
            source: "json"
        )

        var simulatedVersion = "v1.5.20"
        var versionRequests: [Bool] = []
        var remoteCheckCount = 0
        var pendingRemoteCompletion: (@Sendable (Result<String, Error>) -> Void)?
        var pendingUsageCompletion: (@Sendable (Result<UsageSnapshot, Error>) -> Void)?
        var cliUpdateRunCount = 0
        var pendingUpdateCompletion: (@Sendable (CLIUpdateState, String) -> Void)?
        var logs: [String] = []
        var stateChanges = 0

        let provider = AntigravityProvider(
            fetchVersion: { forceRefresh, completion in
                versionRequests.append(forceRefresh)
                completion(simulatedVersion)
            },
            fetchRemoteLatestVersion: { completion in
                remoteCheckCount += 1
                pendingRemoteCompletion = completion
            },
            fetchUsage: { completion in
                pendingUsageCompletion = completion
            },
            runCLIUpdate: { _, completion in
                cliUpdateRunCount += 1
                pendingUpdateCompletion = completion
            },
            logInfo: { message in
                logs.append(message)
            }
        )

        let contentVC = AntigravityContentViewController(provider: provider)
        _ = contentVC.view
        provider.onStateChanged = {
            stateChanges += 1
            contentVC.reloadFromProvider(now: fixedNow)
        }

        // 13a. Initial start(): detects local v1.5.20, does NOT rely on stale local update_status.json
        provider.start()
        expect(versionRequests == [false], "start() calls fetchVersion(forceRefresh: false)")
        expect(provider.cliVersion == "v1.5.20", "start() sets initial cliVersion v1.5.20")
        expect(provider.updateState == .unknown, "start() starts at .unknown instead of trusting stale update_status.json")
        expect(!contentVC.isCheckButtonHidden && contentVC.checkButtonTitle == "检查更新", "Initial UI shows 检查更新 check button")
        expect(contentVC.isInstallButtonHidden, "Initial UI hides install button")
        expect(cliUpdateRunCount == 0, "start() never triggers agy update")
        expect(
            logs.filter { $0.contains("Detected agy version") } == ["Detected agy version: v1.5.20"],
            "First detection logs version exactly once"
        )

        // 13b. refreshCachedStatus() on popover open does NOT overwrite state with stale update_status.json
        provider.refreshCachedStatus()
        expect(provider.updateState == .unknown, "refreshCachedStatus() never injects stale upToDate from update_status.json")

        // 13c. Scheduled refresh queries remote latest version asynchronously without blocking /usage
        provider.refresh(reason: "scheduled-timer")
        expect(versionRequests == [false, true], "refresh(reason:) triggers fetchVersion(forceRefresh: true)")
        expect(remoteCheckCount == 1, "refresh(reason:) triggers remote version check")
        expect(provider.isRefreshing, "Usage fetch remains in-flight independently of version & remote check")
        expect(provider.updateState == .checking, "First remote check shows checking state")
        expect(!contentVC.isCheckButtonHidden && contentVC.checkButtonTitle == "检查中…", "UI shows 检查中… while checking")
        expect(
            logs.filter { $0.contains("Detected agy version") }.count == 1,
            "Unchanged version does not emit duplicate INFO log"
        )

        // Remote responds with same version 1.5.20 -> upToDate
        pendingRemoteCompletion?(.success("1.5.20"))
        pendingRemoteCompletion = nil
        expect(provider.updateState == .upToDate(version: "v1.5.20"), "Same remote version transitions to .upToDate(v1.5.20)")
        expect(!contentVC.isCheckButtonHidden && contentVC.checkButtonTitle == "已是最新", "UI shows 已是最新 on check button")
        expect(contentVC.isInstallButtonHidden, "Install button stays hidden when up to date")
        expect(provider.updateNoticeText == nil, "Background up-to-date check does not spam notice banner")
        expect(cliUpdateRunCount == 0, "Background check never runs agy update")

        pendingUsageCompletion?(.success(dummySnapshot))
        pendingUsageCompletion = nil
        expect(!provider.isRefreshing, "Usage fetch completion ends refreshing state")

        // 13d. Clicking 「已是最新」 ONLY triggers remote check, NEVER runs agy update!
        let checksBeforeTap = remoteCheckCount
        contentVC.simulateTapCheckButton()
        expect(remoteCheckCount == checksBeforeTap + 1, "Tapping 已是最新 triggers remote version check")
        expect(cliUpdateRunCount == 0, "Tapping 已是最新 MUST NOT trigger agy update")
        expect(provider.updateState == .checking, "Tapping 已是最新 transitions to .checking")
        expect(contentVC.checkButtonTitle == "检查中…", "Button shows 检查中… during manual check")

        // Even direct triggerCLIUpdate() while checking/upToDate must be ignored
        provider.triggerCLIUpdate()
        expect(cliUpdateRunCount == 0, "Direct triggerCLIUpdate() ignored while checking")

        // Remote still 1.5.20 -> upToDate with light notice
        pendingRemoteCompletion?(.success("1.5.20"))
        pendingRemoteCompletion = nil
        expect(provider.updateState == .upToDate(version: "v1.5.20"), "Manual check confirms upToDate")
        expect(provider.updateNoticeText == "当前已是最新版本（v1.5.20）", "Manual up-to-date check shows light notice")
        expect(!provider.updateNoticeIsError, "Up-to-date notice is non-error")
        expect(cliUpdateRunCount == 0, "Confirming upToDate never runs agy update")

        // Direct triggerCLIUpdate() while .upToDate must also be ignored
        provider.triggerCLIUpdate()
        expect(cliUpdateRunCount == 0, "Direct triggerCLIUpdate() ignored while .upToDate")

        // 13e. User taps 「已是最新」 again -> remote returns newer version 1.5.25 -> highlights 「立即更新 v1.5.25」 without auto-updating
        contentVC.simulateTapCheckButton()
        expect(cliUpdateRunCount == 0, "Second manual check still does not run agy update")
        pendingRemoteCompletion?(.success("1.5.25"))
        pendingRemoteCompletion = nil
        expect(
            provider.updateState == .updateAvailable(latestVersion: "v1.5.25", message: "发现新版本 v1.5.25"),
            "Newer remote 1.5.25 > 1.5.20 sets .updateAvailable(v1.5.25)"
        )
        expect(contentVC.isCheckButtonHidden, "Check button hides when update is available")
        expect(!contentVC.isInstallButtonHidden, "Install button becomes visible when update is available")
        expect(contentVC.isInstallButtonHighlighted, "Install button is highlighted")
        expect(contentVC.installButtonTitle == "立即更新 v1.5.25", "Install button displays 立即更新 v1.5.25")
        expect(cliUpdateRunCount == 0, "Detecting a newer version MUST NOT auto-run agy update")

        // 13f. Only when user actively clicks 「立即更新」 does agy update execute; failure allows retry
        contentVC.simulateTapInstallButton()
        expect(cliUpdateRunCount == 1, "Actively tapping 立即更新 runs agy update")
        expect(provider.updateState == .updating, "Tapping 立即更新 transitions to .updating")
        expect(contentVC.installButtonTitle == "更新中…", "Install button shows 更新中…")

        // Refresh while updating does not race local version or remote check
        let versionCountDuringUpdate = versionRequests.count
        let remoteCountDuringUpdate = remoteCheckCount
        provider.refresh(reason: "scheduled-timer")
        expect(versionRequests.count == versionCountDuringUpdate, "refresh() skips local version sync while isUpdatingCLI")
        expect(remoteCheckCount == remoteCountDuringUpdate, "refresh() skips remote check while isUpdatingCLI")
        pendingUsageCompletion?(.success(dummySnapshot))
        pendingUsageCompletion = nil

        // Simulate update failure -> shows retry button
        pendingUpdateCompletion?(.updateFailed(reason: "proxy error", latestVersion: nil), "v1.5.20")
        pendingUpdateCompletion = nil
        expect(
            provider.updateState == .updateFailed(reason: "proxy error", latestVersion: "v1.5.25"),
            "Update failure preserves target latestVersion v1.5.25"
        )
        expect(!contentVC.isInstallButtonHidden && contentVC.installButtonTitle == "更新失败 · 重试", "Update failure shows retry button")
        expect(provider.updateNoticeIsError && (provider.updateNoticeText?.contains("proxy error") == true), "Update failure shows error banner")

        // User taps 「更新失败 · 重试」 -> retries agy update and succeeds
        contentVC.simulateTapInstallButton()
        expect(cliUpdateRunCount == 2, "Tapping 更新失败 · 重试 runs agy update again")
        simulatedVersion = "v1.5.25"
        pendingUpdateCompletion?(.updated(newVersion: "v1.5.25", message: "更新成功！当前版本 v1.5.25"), "v1.5.25")
        pendingUpdateCompletion = nil
        expect(provider.cliVersion == "v1.5.25", "Successful update updates cliVersion to v1.5.25")
        expect(!contentVC.isCheckButtonHidden && contentVC.checkButtonTitle == "已更新", "Successful update shows 已更新 on check button")
        expect(contentVC.isInstallButtonHidden, "Successful update hides install button")

        // 13g. Network failure fault tolerance during background refresh & manual check
        // Background refresh remote failure while already updated/upToDate preserves state and does not block /usage
        provider.refresh(reason: "popover-manual")
        expect(provider.isRefreshing, "Manual top refresh starts usage fetch")
        pendingRemoteCompletion?(.failure(CLIUpdateCheckError.networkError("请求超时（8s）")))
        pendingRemoteCompletion = nil
        expect(provider.updateNoticeIsError == false, "Background remote failure does not pop error banner")
        pendingUsageCompletion?(.success(dummySnapshot))
        pendingUsageCompletion = nil
        expect(!provider.isRefreshing && provider.lastErrorMessage == nil, "Usage refresh succeeds even when remote version check fails")

        // Manual check network failure shows checkFailed + error banner + allows manual retry (and NEVER runs agy update)
        let updateCountBeforeFailedCheck = cliUpdateRunCount
        contentVC.simulateTapCheckButton()
        expect(provider.updateState == .checking, "Manual check transitions to .checking")
        pendingRemoteCompletion?(.failure(CLIUpdateCheckError.networkError("网络不可达")))
        pendingRemoteCompletion = nil
        expect(provider.updateState == .checkFailed("网络不可达"), "Manual check failure sets .checkFailed")
        expect(!contentVC.isCheckButtonHidden && contentVC.checkButtonTitle == "检查失败 · 重试", "Check failure shows 检查失败 · 重试")
        expect(contentVC.isInstallButtonHidden, "Check failure never reveals install button")
        expect(provider.updateNoticeIsError && (provider.updateNoticeText?.contains("网络不可达") == true), "Check failure shows error notice")
        expect(cliUpdateRunCount == updateCountBeforeFailedCheck, "Check failure never invokes agy update")

        // Clicking 「检查失败 · 重试」 retries remote check only and recovers cleanly
        contentVC.simulateTapCheckButton()
        expect(provider.updateState == .checking, "Retrying check transitions to .checking")
        expect(cliUpdateRunCount == updateCountBeforeFailedCheck, "Retrying check never invokes agy update")
        pendingRemoteCompletion?(.success("1.5.25"))
        pendingRemoteCompletion = nil
        expect(provider.updateState == .upToDate(version: "v1.5.25"), "Retry check recovers to .upToDate(v1.5.25)")
        expect(contentVC.checkButtonTitle == "已是最新", "Recovered UI displays 已是最新")

        // 13h. Background external upgrade v1.5.25 -> v1.5.26 detected on refresh + transient "CLI" fallback preserved
        let logCountBeforeSame = logs.filter { $0.contains("Detected agy version") }.count
        provider.refresh(reason: "scheduled-timer")
        expect(
            logs.filter { $0.contains("Detected agy version") }.count == logCountBeforeSame,
            "Repeated same-version refresh does not spam version INFO logs"
        )
        pendingRemoteCompletion?(.success("1.5.25"))
        pendingRemoteCompletion = nil
        pendingUsageCompletion?(.success(dummySnapshot))
        pendingUsageCompletion = nil

        simulatedVersion = "v1.5.26"
        provider.refresh(reason: "scheduled-timer")
        expect(provider.cliVersion == "v1.5.26", "Background external upgrade updates cliVersion to v1.5.26")
        expect(
            logs.contains("Detected agy version changed: v1.5.25 -> v1.5.26"),
            "External version change logs one transition INFO line"
        )
        pendingRemoteCompletion?(.success("1.5.26"))
        pendingRemoteCompletion = nil
        pendingUsageCompletion?(.success(dummySnapshot))
        pendingUsageCompletion = nil

        simulatedVersion = "CLI"
        let logCountBeforeTransient = logs.filter { $0.contains("Detected agy version") }.count
        provider.refresh(reason: "scheduled-timer")
        expect(provider.cliVersion == "v1.5.26", "Transient CLI fallback preserves known v1.5.26")
        expect(
            logs.filter { $0.contains("Detected agy version") }.count == logCountBeforeTransient,
            "Transient CLI fallback emits no spurious version log"
        )
        pendingRemoteCompletion?(.success("1.5.26"))
        pendingRemoteCompletion = nil
        pendingUsageCompletion?(.success(dummySnapshot))
        pendingUsageCompletion = nil
    }

    @MainActor
    static func runAgyRunnerEnvironmentTests() {
        let dirtyBase: [String: String] = [
            "ORCA_SESSION_ID": "test-session",
            "ANTIGRAVITY_TRACE": "1",
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
            "CUSTOM_KEEP": "ok",
            "PATH": "/usr/bin:/bin"
        ]

        // 14a. Usage / version checks must explicitly disable agy built-in background auto-update
        let usageEnv = AgyRunner.shared.buildEnvironment(disableAutoUpdate: true, baseEnvironment: dirtyBase)
        expect(
            usageEnv["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true",
            "disableAutoUpdate: true sets AGY_CLI_DISABLE_AUTO_UPDATE=true"
        )
        expect(usageEnv["ORCA_SESSION_ID"] == nil, "disableAutoUpdate: true strips ORCA_* env vars")
        expect(usageEnv["ANTIGRAVITY_TRACE"] == nil, "disableAutoUpdate: true strips ANTIGRAVITY_* env vars")
        expect(usageEnv["CUSTOM_KEEP"] == "ok", "disableAutoUpdate: true preserves unrelated env vars")

        // 14b. Even from a clean base environment, disableAutoUpdate: true still injects AGY_CLI_DISABLE_AUTO_UPDATE=true
        let cleanUsageEnv = AgyRunner.shared.buildEnvironment(disableAutoUpdate: true, baseEnvironment: [:])
        expect(
            cleanUsageEnv["AGY_CLI_DISABLE_AUTO_UPDATE"] == "true",
            "disableAutoUpdate: true injects AGY_CLI_DISABLE_AUTO_UPDATE=true even from empty base env"
        )

        // 14c. Explicit user-triggered `agy update` removes AGY_CLI_DISABLE_AUTO_UPDATE so manual update works
        let updateEnv = AgyRunner.shared.buildEnvironment(disableAutoUpdate: false, baseEnvironment: dirtyBase)
        expect(
            updateEnv["AGY_CLI_DISABLE_AUTO_UPDATE"] == nil,
            "disableAutoUpdate: false strips AGY_CLI_DISABLE_AUTO_UPDATE"
        )
        expect(updateEnv["ORCA_SESSION_ID"] == nil, "disableAutoUpdate: false strips ORCA_* env vars")
        expect(updateEnv["ANTIGRAVITY_TRACE"] == nil, "disableAutoUpdate: false strips ANTIGRAVITY_* env vars")
        expect(updateEnv["CUSTOM_KEEP"] == "ok", "disableAutoUpdate: false preserves unrelated env vars")
    }

    @MainActor
    static func runCountdownAndCardLayoutTests(fixedNow: Date) {
        // 15a. Normal countdowns (popover full suffix + Touch Bar compact)
        let in17m = fixedNow.addingTimeInterval(17 * 60 + 25)
        let in4d23h42m = fixedNow.addingTimeInterval(((4 * 24 + 23) * 60 + 42) * 60 + 10)
        expect(
            UsageFormatter.formatCountdown(from: fixedNow, to: in17m, compact: false, includeRefreshSuffix: true) == "17m 后刷新",
            "17m countdown includes single 后刷新 suffix"
        )
        expect(
            UsageFormatter.formatCountdown(from: fixedNow, to: in4d23h42m, compact: false, includeRefreshSuffix: true) == "4d 23h 42m 后刷新",
            "4d 23h 42m countdown includes single 后刷新 suffix"
        )
        expect(
            UsageFormatter.formatCountdown(from: fixedNow, to: in4d23h42m, compact: true, includeRefreshSuffix: false) == "4d 23h",
            "Compact Touch Bar countdown omits minutes and suffix"
        )

        // 15b. Truly imminent refresh (valid timestamp within <=60s or just elapsed)
        let in30s = fixedNow.addingTimeInterval(30)
        let ago15s = fixedNow.addingTimeInterval(-15)
        expect(
            UsageFormatter.formatCountdown(from: fixedNow, to: in30s, compact: false, includeRefreshSuffix: true) == "即将刷新",
            "Imminent refresh outputs 即将刷新 without duplicate 后刷新"
        )
        expect(
            UsageFormatter.formatCountdown(from: fixedNow, to: ago15s, compact: false, includeRefreshSuffix: true) == "即将刷新",
            "Recently elapsed valid reset time outputs 即将刷新 without duplicate 后刷新"
        )
        expect(
            UsageFormatter.formatCountdown(from: fixedNow, to: in30s, compact: true, includeRefreshSuffix: false) == "即将刷新",
            "Touch Bar compact imminent refresh outputs 即将刷新"
        )

        // 15c. Unix epoch zero / Go zero / nil reset time (100% unused quota)
        let epochZero = Date(timeIntervalSince1970: 0)
        let goZero = UsageParser.parseDate("0001-01-01T00:00:00Z")!
        expect(!UsageFormatter.isValidResetTime(epochZero), "Unix epoch zero is not a valid reset time")
        expect(!UsageFormatter.isValidResetTime(goZero), "Go zero time is not a valid reset time")
        expect(
            UsageFormatter.formatCountdown(from: fixedNow, to: epochZero, compact: false, includeRefreshSuffix: true) == nil,
            "Unix epoch zero returns nil refresh countdown"
        )
        expect(
            UsageFormatter.formatCountdown(from: fixedNow, to: epochZero, compact: true, includeRefreshSuffix: false) == nil,
            "Unix epoch zero returns nil compact countdown"
        )

        let zeroBucket = QuotaBucket(
            id: "3p-weekly",
            name: "Weekly Limit Remaining",
            window: .weekly,
            remainingPercent: 100.0,
            resetTime: epochZero,
            fallbackCountdown: nil
        )
        expect(zeroBucket.refreshCountdownText(now: fixedNow) == nil, "Epoch-zero bucket refreshCountdownText is nil")
        expect(zeroBucket.countdownText(now: fixedNow, compact: true) == nil, "Epoch-zero bucket Touch Bar countdown is nil")

        let emptyBucket = QuotaBucket(
            id: "3p-5h",
            name: "Five Hour Limit Remaining",
            window: .fiveHour,
            remainingPercent: 100.0,
            resetTime: nil,
            fallbackCountdown: nil
        )
        expect(emptyBucket.refreshCountdownText(now: fixedNow) == nil, "Empty resetTime bucket refreshCountdownText is nil")

        // 15d. Parsing JSON and plain text with Unix epoch zero timestamps (1970-01-01 08:00 CST / 1970-01-01T00:00:00Z)
        let unusedJSON = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},{"id":"3p-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}]}]}}}
        """
        do {
            let snap = try UsageParser.parse(unusedJSON, now: fixedNow)
            expectApprox(snap.claudeWeekly?.remainingPercent, 100.0, "Unused JSON Claude weekly is 100%")
            expect(snap.claudeWeekly?.resetTime == nil, "Epoch-zero JSON reset_time normalized to nil")
            expect(snap.claudeWeekly?.refreshCountdownText(now: fixedNow) == nil, "Unused JSON Claude weekly hides countdown")
            expect(snap.claude5h?.refreshCountdownText(now: fixedNow) == nil, "Unused JSON Claude 5h hides countdown")
        } catch {
            expect(false, "Unexpected error parsing unused JSON: \(error)")
        }

        let unusedPlainText = """
        Quota:
        Claude and GPT models  Weekly Limit Remaining     100%      1970-01-01 08:00 CST
        Claude and GPT models  Five Hour Limit Remaining  100%      1970-01-01 08:00 CST
        """
        do {
            let snap = try UsageParser.parse(unusedPlainText, now: fixedNow)
            expectApprox(snap.claudeWeekly?.remainingPercent, 100.0, "Unused text Claude weekly is 100%")
            expect(snap.claudeWeekly?.resetTime == nil, "1970-01-01 08:00 CST normalized to nil")
            expect(snap.claudeWeekly?.refreshCountdownText(now: fixedNow) == nil, "Unused text Claude weekly hides countdown")
            expect(snap.claude5h?.refreshCountdownText(now: fixedNow) == nil, "Unused text Claude 5h hides countdown")
        } catch {
            expect(false, "Unexpected error parsing unused plain text: \(error)")
        }

        // 15e. PopoverQuotaRow hides right countdown label when nil and shows text without duplicate suffix
        let row = PopoverQuotaRow(iconName: "clock", title: "5 小时剩余")
        row.update(percent: 100.0, countdown: nil, colors: Theme.weeklyGradient, glow: Theme.weeklyGlow)
        expect(row.isResetLabelHidden && row.displayedResetText.isEmpty, "PopoverQuotaRow hides resetLabel when countdown is nil")

        row.update(percent: 80.0, countdown: "即将刷新", colors: Theme.weeklyGradient, glow: Theme.weeklyGlow)
        expect(!row.isResetLabelHidden && row.displayedResetText == "即将刷新", "PopoverQuotaRow displays 即将刷新 cleanly")

        row.update(percent: 80.0, countdown: "17m 后刷新", colors: Theme.weeklyGradient, glow: Theme.weeklyGlow)
        expect(!row.isResetLabelHidden && row.displayedResetText == "17m 后刷新", "PopoverQuotaRow displays 17m 后刷新 cleanly")

        // 15f. PopoverCardFactory section card contains only title label in header (no subtitle)
        let card = PopoverCardFactory.makeSectionCard(iconName: "googlegemini", title: "Gemini 模型组", rows: [row])
        let headerLabels = (card.subviews.first as? NSStackView)?
            .arrangedSubviews.first?
            .subviews.compactMap { $0 as? NSTextField } ?? []
        expect(headerLabels.map(\.stringValue) == ["Gemini 模型组"], "Section card header only renders title without subtitle")
    }
}
