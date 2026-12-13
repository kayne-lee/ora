import Foundation
import Observation

@MainActor
@Observable
public final class UsageStore {
    public private(set) var snapshot: UsageSnapshot
    public var selectedRange: UsageRange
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
    public var onSnapshotUpdated: ((UsageSnapshot) -> Void)?

    @ObservationIgnored private var sources: [any UsageSource]
    @ObservationIgnored private let cache: UsageCache?
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var watcher: DirectoryWatcher?
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var activeRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var pendingRefreshNow: Date?
    @ObservationIgnored private var isStarted: Bool = false

    public init(
        sources: [any UsageSource],
        cache: UsageCache? = UsageCache(),
        refreshIntervalSeconds: TimeInterval = 60,
        calendar: Calendar = .current
    ) {
        self.sources = sources
        self.cache = cache
        self.refreshIntervalSeconds = max(1.0, refreshIntervalSeconds)
        self.calendar = calendar
        self.selectedRange = .today
        self.snapshot = UsageSnapshot(range: .today, agents: [])
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        if snapshot.agents.isEmpty, let cached = cache?.load() {
            snapshot = cached
        }

        restartWatcher()
        restartPollingTask()
        triggerRefresh()
    }

    public func stop() {
        isStarted = false
        watcher?.stop()
        watcher = nil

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

    public func selectRange(_ range: UsageRange) {
        selectedRange = range
        triggerRefresh()
    }

    public func updateSources(_ newSources: [any UsageSource]) {
        sources = newSources
        if isStarted {
            restartWatcher()
        }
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
            let passRange = selectedRange
            let passSources = sources
            let passStartDate = passRange.startDate(relativeTo: passNow, calendar: calendar)
            let passCache = cache

            let agents = await Self.fetchAgents(
                sources: passSources,
                startDate: passStartDate,
                now: passNow
            )

            guard !Task.isCancelled else { break }

            let newSnapshot = UsageSnapshot(
                range: passRange,
                agents: agents,
                updatedAt: passNow
            )

            // Skip publishing a superseded range if a newer range switch is already queued.
            let hasQueuedRangeChange = pendingRefreshNow != nil && selectedRange != passRange
            if !hasQueuedRangeChange {
                snapshot = newSnapshot
                await Self.saveCache(passCache, snapshot: newSnapshot)
                guard !Task.isCancelled else { break }
                onSnapshotUpdated?(newSnapshot)
            }

            if let queuedNow = pendingRefreshNow {
                pendingRefreshNow = nil
                nextNow = queuedNow
            }
        }
    }

    private func restartWatcher() {
        watcher?.stop()
        let directories = sources.map(\.rootDirectory)
        let newWatcher = DirectoryWatcher(directories: directories) { [weak self] in
            Task { @MainActor [weak self] in
                await self?.refresh()
            }
        }
        watcher = newWatcher
        newWatcher.start()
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

    nonisolated private static func fetchAgents(
        sources: [any UsageSource],
        startDate: Date,
        now: Date
    ) async -> [AgentUsage] {
        await withTaskGroup(of: (Int, AgentUsage).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    let usage = await source.load(since: startDate, now: now)
                    return (index, usage)
                }
            }

            var ordered = [AgentUsage?](repeating: nil, count: sources.count)
            for await (index, usage) in group {
                ordered[index] = usage
            }
            return ordered.compactMap { $0 }
        }
    }

    nonisolated private static func saveCache(_ cache: UsageCache?, snapshot: UsageSnapshot) async {
        cache?.save(snapshot)
    }
}
