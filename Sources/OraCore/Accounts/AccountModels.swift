import Foundation

public enum AccountService: String, Codable, CaseIterable, Sendable, Identifiable {
    case claude, codex, gemini, grok, opencode

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Antigravity"
        case .grok: return "Grok"
        case .opencode: return "OpenCode"
        }
    }

    public var defaultConfigDirectory: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .claude: return home.appendingPathComponent(".claude", isDirectory: true)
        case .codex: return home.appendingPathComponent(".codex", isDirectory: true)
        case .gemini: return nil
        case .grok: return nil
        case .opencode: return home.appendingPathComponent(".local/share/opencode", isDirectory: true)
        }
    }

    public var supportsCustomFolder: Bool { self != .grok && self != .gemini && self != .opencode }

    /// The command a person runs to sign in again.
    public var cliName: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .gemini: return "agy"
        case .grok: return "grok"
        case .opencode: return "opencode"
        }
    }
}

public struct ConnectedAccount: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var service: AccountService
    public var configDirectory: String?
    public var label: String?

    public init(id: UUID = UUID(), service: AccountService, configDirectory: String? = nil, label: String? = nil) {
        self.id = id
        self.service = service
        self.configDirectory = configDirectory
        self.label = label
    }
}

public enum AccountStatus: Codable, Sendable, Equatable {
    case ok
    case signInAgain(hint: String)
    case unavailable(String)

    public static let rateLimited = AccountStatus.unavailable("Rate limited, retrying in 5 min")

    public var isRateLimited: Bool { self == .rateLimited }
}

public struct AccountUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID { account.id }
    public var account: ConnectedAccount
    public var email: String?
    public var plan: String?
    public var windows: [RateLimitWindow]
    public var status: AccountStatus
    public var fetchedAt: Date

    public init(
        account: ConnectedAccount,
        email: String? = nil,
        plan: String? = nil,
        windows: [RateLimitWindow] = [],
        status: AccountStatus = .ok,
        fetchedAt: Date = Date()
    ) {
        self.account = account
        self.email = email
        self.plan = plan
        self.windows = windows
        self.status = status
        self.fetchedAt = fetchedAt
    }

    public var lowestPercentLeft: Double? {
        windows.map { 100.0 - $0.usedPercent }.min()
    }

    public var severity: LimitSeverity {
        windows.map(\.usedPercent).max().map(LimitSeverity.from(usedPercent:)) ?? .normal
    }
}

public struct DiscoveredLogin: Sendable, Equatable {
    public var email: String?
    public var plan: String?

    public init(email: String? = nil, plan: String? = nil) {
        self.email = email
        self.plan = plan
    }
}

public protocol AccountUsageProvider: Sendable {
    var service: AccountService { get }
    func discover(configDirectory: String?) async -> DiscoveredLogin?
    func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage
}

public struct UsageDashboard: Codable, Sendable, Equatable {
    public var accounts: [AccountUsage]
    public var updatedAt: Date

    public init(accounts: [AccountUsage], updatedAt: Date = Date()) {
        // Most left first: with several accounts, the one to switch to next is on top.
        self.accounts = accounts.sorted { lhs, rhs in
            switch (lhs.lowestPercentLeft, rhs.lowestPercentLeft) {
            case let (l?, r?) where l != r: return l > r
            case (.some, nil): return true
            case (nil, .some): return false
            default: return lhs.account.service.displayName < rhs.account.service.displayName
            }
        }
        self.updatedAt = updatedAt
    }

    /// Each service counts its best account, so draining one of several logins in turn does not
    /// raise the alarm; the ring then shows the service with the least left.
    public var lowestPercentLeft: Double? {
        var best: [AccountService: Double] = [:]
        for usage in accounts {
            guard let left = usage.lowestPercentLeft else { continue }
            best[usage.account.service] = max(best[usage.account.service] ?? left, left)
        }
        return best.values.min()
    }

    public var severity: LimitSeverity {
        lowestPercentLeft.map { LimitSeverity.from(usedPercent: 100 - $0) } ?? .normal
    }

    public static let empty = UsageDashboard(accounts: [], updatedAt: Date(timeIntervalSince1970: 0))
}
