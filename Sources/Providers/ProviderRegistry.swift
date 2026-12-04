import Foundation

@MainActor
public final class ProviderRegistry {
    public nonisolated static let defaultOrderKey = "com.yuyu.neonbar.providerOrder"
    public nonisolated static let defaultSelectedKey = "com.yuyu.neonbar.selectedProviderID"

    private let defaults: UserDefaults
    private let orderKey: String
    private let selectedKey: String

    private var registeredByID: [String: any UsageProvider] = [:]
    private var registrationOrder: [String] = []
    private(set) public var providerOrder: [String] = []
    private(set) public var selectedProviderID: String = ""

    public var onOrderChanged: (() -> Void)?
    public var onSelectionChanged: ((String) -> Void)?
    public var onProviderStateChanged: ((any UsageProvider) -> Void)?

    public init(
        providers: [any UsageProvider] = [],
        defaults: UserDefaults = .standard,
        orderKey: String = ProviderRegistry.defaultOrderKey,
        selectedKey: String = ProviderRegistry.defaultSelectedKey
    ) {
        self.defaults = defaults
        self.orderKey = orderKey
        self.selectedKey = selectedKey

        for provider in providers {
            addInternal(provider)
        }

        let savedOrder = defaults.stringArray(forKey: orderKey) ?? []
        self.providerOrder = Self.mergeOrder(savedOrder: savedOrder, registeredOrder: registrationOrder)
        persistOrder()

        let savedSelected = defaults.string(forKey: selectedKey)
        if let savedSelected, registeredByID[savedSelected] != nil {
            self.selectedProviderID = savedSelected
        } else {
            self.selectedProviderID = self.providerOrder.first ?? ""
        }
        persistSelected()
    }

    public var orderedProviders: [any UsageProvider] {
        providerOrder.compactMap { registeredByID[$0] }
    }

    /// Touch Bar Control Strip pill & Menu Bar ALWAYS bind to the first provider in `orderedProviders`.
    public var primaryProvider: (any UsageProvider)? {
        orderedProviders.first
    }

    public var selectedProvider: (any UsageProvider)? {
        if let p = registeredByID[selectedProviderID] {
            return p
        }
        return primaryProvider
    }

    public func provider(for id: String) -> (any UsageProvider)? {
        registeredByID[id]
    }

    public func register(_ provider: any UsageProvider) {
        let alreadyExists = registeredByID[provider.id] != nil
        addInternal(provider)
        if !alreadyExists {
            let savedOrder = defaults.stringArray(forKey: orderKey) ?? providerOrder
            providerOrder = Self.mergeOrder(savedOrder: savedOrder, registeredOrder: registrationOrder)
            persistOrder()
            if selectedProviderID.isEmpty || registeredByID[selectedProviderID] == nil {
                selectedProviderID = providerOrder.first ?? ""
                persistSelected()
            }
            onOrderChanged?()
        }
    }

    @discardableResult
    public func selectProvider(id: String) -> Bool {
        guard registeredByID[id] != nil else { return false }
        guard selectedProviderID != id else { return false }
        selectedProviderID = id
        persistSelected()
        onSelectionChanged?(id)
        return true
    }

    @discardableResult
    public func moveProvider(fromIndex: Int, toIndex: Int) -> Bool {
        guard fromIndex != toIndex,
              fromIndex >= 0, fromIndex < providerOrder.count,
              toIndex >= 0, toIndex < providerOrder.count else {
            return false
        }
        let movedID = providerOrder.remove(at: fromIndex)
        providerOrder.insert(movedID, at: toIndex)
        persistOrder()
        onOrderChanged?()
        return true
    }

    public func reorderProviders(_ requestedOrder: [String]) {
        let merged = Self.mergeOrder(savedOrder: requestedOrder, registeredOrder: registrationOrder)
        guard merged != providerOrder else { return }
        providerOrder = merged
        persistOrder()
        onOrderChanged?()
    }

    public func primarySummary(now: Date = Date()) -> ProviderSummary? {
        primaryProvider?.makeSummary(now: now)
    }

    public func startAll() {
        for provider in orderedProviders {
            provider.start()
        }
    }

    public func stopAll() {
        for provider in orderedProviders {
            provider.stop()
        }
    }

    public func refreshAll(reason: String) {
        for provider in orderedProviders {
            provider.refresh(reason: reason)
        }
    }

    public func refreshCachedStatuses() {
        for provider in orderedProviders {
            provider.refreshCachedStatus()
        }
    }

    /// Merges a persisted order with currently registered IDs:
    /// - Preserves persisted order for still-registered providers (deduplicated)
    /// - Drops removed/unknown IDs
    /// - Appends newly registered providers at the end in registration order
    public static func mergeOrder(savedOrder: [String], registeredOrder: [String]) -> [String] {
        let validSet = Set(registeredOrder)
        var result: [String] = []
        var seen: Set<String> = []

        for id in savedOrder where validSet.contains(id) && !seen.contains(id) {
            result.append(id)
            seen.insert(id)
        }

        for id in registeredOrder where !seen.contains(id) {
            result.append(id)
            seen.insert(id)
        }

        return result
    }

    private func addInternal(_ provider: any UsageProvider) {
        if registeredByID[provider.id] == nil {
            registrationOrder.append(provider.id)
        }
        registeredByID[provider.id] = provider
        provider.onStateChanged = { [weak self, weak provider] in
            guard let self, let provider else { return }
            self.onProviderStateChanged?(provider)
        }
    }

    private func persistOrder() {
        defaults.set(providerOrder, forKey: orderKey)
    }

    private func persistSelected() {
        if !selectedProviderID.isEmpty {
            defaults.set(selectedProviderID, forKey: selectedKey)
        }
    }
}
