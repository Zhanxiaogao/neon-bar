import AppKit
import Foundation

@MainActor
public protocol ProviderContentViewController: NSViewController {
    var onPreferredSizeChanged: (() -> Void)? { get set }
    var layoutDiagnosticsSummary: String { get }
    func reloadFromProvider(now: Date)
}

@MainActor
public protocol UsageProvider: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var productIconName: String { get }
    var subtitle: String { get }
    var supportsCLIUpdate: Bool { get }

    var isRefreshing: Bool { get }
    var lastUpdatedAt: Date? { get }
    var lastErrorMessage: String? { get }

    var onStateChanged: (() -> Void)? { get set }

    func start()
    func stop()
    func refresh(reason: String)
    func refreshCachedStatus()
    func makeSummary(now: Date) -> ProviderSummary
    func makeContentViewController() -> any ProviderContentViewController
}

public extension UsageProvider {
    func start() {}
    func stop() {}
    func refreshCachedStatus() {}
}
