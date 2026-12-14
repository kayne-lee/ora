import Foundation
import Observation

@MainActor
@Observable
public final class UsageStore {
    public private(set) var dashboard: UsageDashboard
    public private(set) var isRefreshing: Bool = false
    public var showPercentInMenuBar: Bool = true
    public var refreshIntervalSeconds: TimeInterval {
        didSet {
            let clamped = max(1.0, refreshIntervalSeconds)
            if clamped != refreshIntervalSeconds {
                refreshIntervalSeconds = clamped
                return
            }
            if isStarted {
                restartPollingTask()
            }
        }
    }
    public var onDashboardUpdated: ((UsageDashboard) -> Void)?

    @ObservationIgnored private let providers: [any AccountUsageProvider]
    @ObservationIgnored private var accounts: [ConnectedAccount]
    @ObservationIgnored private let cache: UsageCache?
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var activeRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var pendingRefreshNow: Date?
    @ObservationIgnored private var isStarted: Bool = false
    /// When each account last reported rate limited; entries are skipped for `rateLimitBackoff`.
    @ObservationIgnored private var rateLimitedAt: [UUID: Date] = [:]
    @ObservationIgnored private let rateLimitBackoff: TimeInterval = 300

    public init(
        providers: [any AccountUsageProvider],
        accounts: [ConnectedAccount],
        cache: UsageCache? = UsageCache(),
        refreshIntervalSeconds: TimeInterval = 60
    ) {
        self.providers = providers
        self.accounts = accounts
        self.cache = cache
        self.refreshIntervalSeconds = max(1.0, refreshIntervalSeconds)
        self.dashboard = .empty
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        if dashboard.accounts.isEmpty, let cached = cache?.load() {
            dashboard = cached
        }

        restartPollingTask()
        triggerRefresh()
    }

    public func stop() {
        isStarted = false
        pollingTask?.cancel()
        pollingTask = nil

        pendingRefreshNow = nil
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
        isRefreshing = false
    }

    public func refresh(now: Date = Date()) async {
        if let existingTask = activeRefreshTask {
            pendingRefreshNow = now
            await existingTask.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runRefreshLoop(initialNow: now)
        }
        activeRefreshTask = task
        await task.value
    }

    public func updateAccounts(_ accounts: [ConnectedAccount]) {
        self.accounts = accounts
        triggerRefresh()
    }

    // MARK: - Private

    private func triggerRefresh() {
        Task { @MainActor [weak self] in
            await self?.refresh()
        }
    }

    private func runRefreshLoop(initialNow: Date) async {
        isRefreshing = true
        defer {
            isRefreshing = false
            activeRefreshTask = nil
            pendingRefreshNow = nil
        }

        var nextNow: Date? = initialNow
        while let passNow = nextNow, !Task.isCancelled {
            nextNow = nil
            let passAccounts = accounts
            let previous = Dictionary(dashboard.accounts.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            let skipped = passAccounts.compactMap { account -> AccountUsage? in
                guard let at = rateLimitedAt[account.id], passNow.timeIntervalSince(at) < rateLimitBackoff else { return nil }
                return previous[account.id]
            }
            let skippedIDs = Set(skipped.map(\.id))
            let toFetch = passAccounts.filter { !skippedIDs.contains($0.id) }

            let fetched = await Self.fetchAll(providers: providers, accounts: toFetch, now: passNow)
            guard !Task.isCancelled else { break }

            for usage in fetched {
                rateLimitedAt[usage.id] = usage.status.isRateLimited ? passNow : nil
            }
            let ids = Set(passAccounts.map(\.id))
            rateLimitedAt = rateLimitedAt.filter { ids.contains($0.key) }

            let newDashboard = UsageDashboard(accounts: fetched + skipped, updatedAt: passNow)
            dashboard = newDashboard
            cache?.save(newDashboard)
            onDashboardUpdated?(newDashboard)

            if let queuedNow = pendingRefreshNow {
                pendingRefreshNow = nil
                nextNow = queuedNow
            }
        }
    }

    private func restartPollingTask() {
        pollingTask?.cancel()
        let interval = max(1.0, refreshIntervalSeconds)
        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self, self.isStarted else { break }
                await self.refresh()
            }
        }
    }

    nonisolated private static func fetchAll(
        providers: [any AccountUsageProvider],
        accounts: [ConnectedAccount],
        now: Date
    ) async -> [AccountUsage] {
        await withTaskGroup(of: AccountUsage.self) { group in
            for account in accounts {
                guard let provider = providers.first(where: { $0.service == account.service }) else {
                    group.addTask {
                        AccountUsage(account: account, status: .unavailable("No provider for \(account.service.displayName)"), fetchedAt: now)
                    }
                    continue
                }
                group.addTask { await provider.fetchUsage(for: account, now: now) }
            }
            var results: [AccountUsage] = []
            for await usage in group { results.append(usage) }
            return results
        }
    }
}
