import Foundation

/// Adds one account per service already signed in on this Mac, once.
@MainActor
public func runFirstLaunchDiscovery(store: AccountStore, providers: [any AccountUsageProvider]) async {
    guard !store.hasRunFirstLaunchDiscovery else { return }
    for provider in providers where await provider.discover(configDirectory: nil) != nil {
        store.add(ConnectedAccount(service: provider.service))
    }
    store.hasRunFirstLaunchDiscovery = true
}
