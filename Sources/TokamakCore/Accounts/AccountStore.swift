import Foundation
import Observation

@MainActor
@Observable
public final class AccountStore {
    public private(set) var accounts: [ConnectedAccount]

    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let storageKey: String
    @ObservationIgnored private static let discoveredKey = "tokamak.accounts.discovered.v1"

    public init(userDefaults: UserDefaults = .standard, storageKey: String = "tokamak.accounts.v1") {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        self.accounts = userDefaults.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode([ConnectedAccount].self, from: $0) } ?? []
    }

    public var hasRunFirstLaunchDiscovery: Bool {
        get { userDefaults.bool(forKey: Self.discoveredKey) }
        set { userDefaults.set(newValue, forKey: Self.discoveredKey) }
    }

    @discardableResult
    public func add(_ account: ConnectedAccount) -> Bool {
        let folder = Self.resolvedFolder(account)
        if accounts.contains(where: { $0.service == account.service && Self.resolvedFolder($0) == folder }) {
            return false
        }
        accounts.append(account)
        persist()
        return true
    }

    public func remove(id: UUID) {
        accounts.removeAll { $0.id == id }
        persist()
    }

    public func rename(id: UUID, label: String?) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].label = label
        persist()
    }

    private func persist() {
        userDefaults.set(try? JSONEncoder().encode(accounts), forKey: storageKey)
    }

    private static func resolvedFolder(_ account: ConnectedAccount) -> String? {
        if let path = account.configDirectory {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        }
        return account.service.defaultConfigDirectory?.standardizedFileURL.path
    }
}
