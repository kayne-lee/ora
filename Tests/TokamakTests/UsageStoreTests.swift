import Foundation
import Testing
@testable import TokamakCore

// MARK: - Test Doubles

private actor ConcurrencyTracker {
    private var inFlight = 0
    private var maxConcurrent = 0

    func enter() {
        inFlight += 1
        if inFlight > maxConcurrent {
            maxConcurrent = inFlight
        }
    }

    func exit() {
        inFlight -= 1
    }

    func peakConcurrency() -> Int {
        maxConcurrent
    }
}

private actor MockUsageSource: UsageSource {
    nonisolated let agent: AgentKind
    nonisolated let rootDirectory: URL

    private let delay: Duration
    private let tracker: ConcurrencyTracker?
    private let tokensPerRange: [UsageRange: Int]
    private var recordedStartDates: [Date] = []
    private var loadCount: Int = 0
    private var calendar: Calendar

    init(
        agent: AgentKind,
        rootDirectory: URL = FileManager.default.temporaryDirectory,
        delay: Duration = .zero,
        tracker: ConcurrencyTracker? = nil,
        tokensPerRange: [UsageRange: Int] = [.today: 1_000, .sevenDays: 7_000, .thirtyDays: 30_000],
        calendar: Calendar = .current
    ) {
        self.agent = agent
        self.rootDirectory = rootDirectory
        self.delay = delay
        self.tracker = tracker
        self.tokensPerRange = tokensPerRange
        self.calendar = calendar
    }

    func load(since startDate: Date, now: Date) async -> AgentUsage {
        await tracker?.enter()
        defer {
            let tracker = self.tracker
            Task { await tracker?.exit() }
        }

        loadCount += 1
        recordedStartDates.append(startDate)

        if delay > .zero {
            try? await Task.sleep(for: delay)
        }

        let matchedRange: UsageRange
        if startDate == UsageRange.today.startDate(relativeTo: now, calendar: calendar) {
            matchedRange = .today
        } else if startDate == UsageRange.sevenDays.startDate(relativeTo: now, calendar: calendar) {
            matchedRange = .sevenDays
        } else {
            matchedRange = .thirtyDays
        }

        let count = tokensPerRange[matchedRange] ?? 0
        return AgentUsage(
            agent: agent,
            isInstalled: true,
            tokens: TokenBreakdown(inputTokens: count),
            sessionCount: count > 0 ? 1 : 0,
            lastUpdated: now
        )
    }

    func totalLoads() -> Int {
        loadCount
    }

    func startDates() -> [Date] {
        recordedStartDates
    }
}

private actor GatedUsageSource: UsageSource {
    nonisolated let agent: AgentKind = .claudeCode
    nonisolated let rootDirectory: URL = FileManager.default.temporaryDirectory

    private var loadCount = 0
    private var enteredFirstLoadContinuation: CheckedContinuation<Void, Never>?
    private var hasEnteredFirstLoad = false
    private var releaseFirstLoadContinuation: CheckedContinuation<Void, Never>?
    private var isReleased = false

    func load(since startDate: Date, now: Date) async -> AgentUsage {
        loadCount += 1
        let currentLoad = loadCount

        if currentLoad == 1 {
            hasEnteredFirstLoad = true
            enteredFirstLoadContinuation?.resume()
            enteredFirstLoadContinuation = nil

            if !isReleased {
                await withCheckedContinuation { continuation in
                    releaseFirstLoadContinuation = continuation
                }
            }
        }

        return AgentUsage(
            agent: agent,
            isInstalled: true,
            tokens: TokenBreakdown(inputTokens: currentLoad * 100),
            sessionCount: currentLoad,
            lastUpdated: now
        )
    }

    func waitUntilFirstLoadStarts() async {
        if hasEnteredFirstLoad { return }
        await withCheckedContinuation { continuation in
            enteredFirstLoadContinuation = continuation
        }
    }

    func releaseFirstLoad() {
        isReleased = true
        releaseFirstLoadContinuation?.resume()
        releaseFirstLoadContinuation = nil
    }

    func totalLoads() -> Int {
        loadCount
    }
}

private actor EventCounter {
    private var count = 0
    private var waiters: [(target: Int, continuation: CheckedContinuation<Bool, Never>)] = []

    func increment() {
        count += 1
        let ready = waiters.filter { count >= $0.target }
        waiters.removeAll { count >= $0.target }
        for waiter in ready {
            waiter.continuation.resume(returning: true)
        }
    }

    func currentCount() -> Int {
        count
    }

    func waitForCount(atLeast target: Int, timeout: Duration) async -> Bool {
        if count >= target {
            return true
        }

        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await self.registerWaiter(target: target)
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }

            let result = await group.next() ?? false
            group.cancelAll()
            self.cancelWaiters()
            return result
        }
    }

    private func registerWaiter(target: Int) async -> Bool {
        if count >= target {
            return true
        }
        return await withCheckedContinuation { continuation in
            waiters.append((target: target, continuation: continuation))
        }
    }

    private func cancelWaiters() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.continuation.resume(returning: false)
        }
    }
}

// MARK: - Suite

@Suite("UsageStoreTests")
struct UsageStoreTests {
    @Test("UsageCache round-trips a UsageSnapshot atomically")
    func usageCacheRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-cache-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cacheURL = tempDir
            .appendingPathComponent("nested", isDirectory: true)
            .appendingPathComponent("usage-cache.json")
        let cache = UsageCache(cacheURL: cacheURL)

        let timestamp = Date(timeIntervalSince1970: 1_797_120_000)
        let original = UsageSnapshot(
            range: .sevenDays,
            agents: [
                AgentUsage(
                    agent: .claudeCode,
                    isInstalled: true,
                    tokens: TokenBreakdown(inputTokens: 1_200, outputTokens: 800, cacheCreationTokens: 50, cacheReadTokens: 450),
                    sessionCount: 3,
                    rateLimits: [
                        RateLimitWindow(
                            id: "claude-5h",
                            label: "5h window",
                            usedPercent: 64.0,
                            windowMinutes: 300,
                            resetsAt: timestamp.addingTimeInterval(3600),
                            isEstimated: true
                        )
                    ],
                    topProjects: [ProjectUsage(name: "tokamak", tokens: TokenBreakdown(inputTokens: 1_200), sessionCount: 3)],
                    topModels: [ModelUsage(model: "claude-opus-4", tokens: TokenBreakdown(inputTokens: 1_200), messageCount: 4)],
                    dailyTotals: [DailyUsage(date: timestamp, tokens: TokenBreakdown(inputTokens: 1_200))],
                    lastUpdated: timestamp,
                    estimatedCostUSD: 4.10
                )
            ],
            updatedAt: timestamp
        )

        cache.save(original)
        #expect(FileManager.default.fileExists(atPath: cacheURL.path(percentEncoded: false)))

        let loaded = cache.load()
        #expect(loaded == original)
    }

    @Test("UsageCache soft-fails and returns nil for missing or corrupt cache files")
    func usageCacheResilience() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-cache-corrupt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingCache = UsageCache(cacheURL: tempDir.appendingPathComponent("missing.json"))
        #expect(missingCache.load() == nil)

        let corruptURL = tempDir.appendingPathComponent("corrupt.json")
        try Data("{not valid json!!!".utf8).write(to: corruptURL)
        let corruptCache = UsageCache(cacheURL: corruptURL)
        #expect(corruptCache.load() == nil)

        let directoryAsFileCache = UsageCache(cacheURL: tempDir)
        #expect(directoryAsFileCache.load() == nil)
    }

    @Test("UsageStore queries sources concurrently, preserves source order, writes cache, and fires callback")
    @MainActor
    func usageStoreConcurrentRefreshAndOrder() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-store-concurrent-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = UsageCache(cacheURL: tempDir.appendingPathComponent("cache.json"))
        let tracker = ConcurrencyTracker()

        // First source is slower than second; final order must still be [claudeCode, codex].
        let slowClaude = MockUsageSource(
            agent: .claudeCode,
            delay: .milliseconds(90),
            tracker: tracker,
            tokensPerRange: [.today: 12_000]
        )
        let fastCodex = MockUsageSource(
            agent: .codex,
            delay: .milliseconds(15),
            tracker: tracker,
            tokensPerRange: [.today: 3_400]
        )

        let store = UsageStore(sources: [slowClaude, fastCodex], cache: cache)
        var callbackSnapshots: [UsageSnapshot] = []
        store.onSnapshotUpdated = { snapshot in
            callbackSnapshots.append(snapshot)
        }

        let now = Date(timeIntervalSince1970: 1_797_120_000)
        await store.refresh(now: now)

        #expect(store.isRefreshing == false)
        #expect(store.snapshot.agents.map(\.agent) == [.claudeCode, .codex])
        #expect(store.snapshot.agents[0].tokens.totalTokens == 12_000)
        #expect(store.snapshot.agents[1].tokens.totalTokens == 3_400)
        #expect(store.snapshot.updatedAt == now)
        #expect(callbackSnapshots.count == 1)
        #expect(callbackSnapshots.first == store.snapshot)
        #expect(cache.load() == store.snapshot)
        #expect(await tracker.peakConcurrency() >= 2)
    }

    @Test("UsageStore range switching queries sources with the matching range startDate")
    @MainActor
    func usageStoreRangeSwitching() async {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let mock = MockUsageSource(
            agent: .claudeCode,
            tokensPerRange: [.today: 1_000, .sevenDays: 7_000, .thirtyDays: 30_000],
            calendar: calendar
        )
        let store = UsageStore(sources: [mock], cache: nil, calendar: calendar)

        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 14, minute: 0))!
        await store.refresh(now: now)
        #expect(store.snapshot.range == .today)
        #expect(store.snapshot.agents.first?.tokens.totalTokens == 1_000)

        store.selectRange(.sevenDays)
        // Wait briefly for the triggered refresh or await explicit refresh at deterministic `now`.
        await store.refresh(now: now)
        #expect(store.selectedRange == .sevenDays)
        #expect(store.snapshot.range == .sevenDays)
        #expect(store.snapshot.agents.first?.tokens.totalTokens == 7_000)

        store.selectRange(.thirtyDays)
        await store.refresh(now: now)
        #expect(store.selectedRange == .thirtyDays)
        #expect(store.snapshot.range == .thirtyDays)
        #expect(store.snapshot.agents.first?.tokens.totalTokens == 30_000)

        let startDates = await mock.startDates()
        #expect(startDates.contains(UsageRange.today.startDate(relativeTo: now, calendar: calendar)))
        #expect(startDates.contains(UsageRange.sevenDays.startDate(relativeTo: now, calendar: calendar)))
        #expect(startDates.contains(UsageRange.thirtyDays.startDate(relativeTo: now, calendar: calendar)))
    }

    @Test("UsageStore coalesces overlapping refresh calls into a single pending re-run")
    @MainActor
    func usageStoreRefreshCoalescing() async {
        let gatedSource = GatedUsageSource()
        let store = UsageStore(sources: [gatedSource], cache: nil)

        let firstTask = Task { @MainActor in
            await store.refresh(now: Date(timeIntervalSince1970: 1_000))
        }

        await gatedSource.waitUntilFirstLoadStarts()
        #expect(store.isRefreshing == true)

        // Enqueue three overlapping refresh calls while the first scan is still running.
        let secondTask = Task { @MainActor in
            await store.refresh(now: Date(timeIntervalSince1970: 2_000))
        }
        let thirdTask = Task { @MainActor in
            await store.refresh(now: Date(timeIntervalSince1970: 3_000))
        }
        let fourthTask = Task { @MainActor in
            await store.refresh(now: Date(timeIntervalSince1970: 4_000))
        }

        // Let the overlapping tasks enter `store.refresh` on MainActor.
        await Task.yield()
        await Task.yield()

        await gatedSource.releaseFirstLoad()

        await firstTask.value
        await secondTask.value
        await thirdTask.value
        await fourthTask.value

        #expect(store.isRefreshing == false)
        // Exactly 2 scans: the initial scan plus 1 coalesced re-run for the 3 overlapping callers.
        #expect(await gatedSource.totalLoads() == 2)
        #expect(store.snapshot.updatedAt == Date(timeIntervalSince1970: 4_000))
        #expect(store.snapshot.agents.first?.tokens.totalTokens == 200)
    }

    @Test("UsageStore start() loads cached snapshot and updateSources() swaps active sources")
    @MainActor
    func usageStoreStartLoadsCacheAndUpdateSources() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-store-start-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = UsageCache(cacheURL: tempDir.appendingPathComponent("usage-cache.json"))
        let cachedSnapshot = UsageSnapshot(
            range: .today,
            agents: [
                AgentUsage(
                    agent: .claudeCode,
                    isInstalled: true,
                    tokens: TokenBreakdown(inputTokens: 999),
                    sessionCount: 1
                )
            ]
        )
        cache.save(cachedSnapshot)

        let gatedSource = GatedUsageSource()
        let store = UsageStore(sources: [gatedSource], cache: cache, refreshIntervalSeconds: 300)
        store.start()
        defer { store.stop() }

        // Immediately after start(), cached snapshot should already be loaded.
        #expect(store.snapshot == cachedSnapshot)

        await gatedSource.releaseFirstLoad()
        let codexReplacement = MockUsageSource(
            agent: .codex,
            rootDirectory: tempDir,
            tokensPerRange: [.today: 5_555]
        )
        store.updateSources([codexReplacement])
        await store.refresh()

        #expect(store.snapshot.agents.map(\.agent) == [.codex])
        #expect(store.snapshot.agents.first?.tokens.totalTokens == 5_555)
    }

    @Test("DirectoryWatcher detects file writes in a temp directory and handles missing directories cleanly")
    func directoryWatcherDetectsWritesAndHandlesMissingPaths() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-watcher-test-\(UUID().uuidString)", isDirectory: true)
        let nestedDir = tempRoot.appendingPathComponent("project-a", isDirectory: true)
        let missingDir = tempRoot.appendingPathComponent("does-not-exist", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Empty list and non-existent-only watcher should start and stop cleanly without crashing.
        let emptyWatcher = DirectoryWatcher(directories: [], debounceInterval: 0.1) {}
        emptyWatcher.start()
        emptyWatcher.stop()

        let missingOnlyWatcher = DirectoryWatcher(directories: [missingDir], debounceInterval: 0.1) {}
        missingOnlyWatcher.start()
        missingOnlyWatcher.stop()

        let counter = EventCounter()
        let watcher = DirectoryWatcher(
            directories: [tempRoot, missingDir],
            debounceInterval: 0.15
        ) {
            Task { await counter.increment() }
        }
        watcher.start()
        defer { watcher.stop() }

        // Give FSEvents a brief moment to register before writing.
        try? await Task.sleep(for: .milliseconds(150))

        // Perform a rapid burst of writes in a nested directory; debounce should coalesce them.
        let logFile = nestedDir.appendingPathComponent("session.jsonl")
        for index in 1...5 {
            let line = "{\"seq\":\(index)}\n"
            try Data(line.utf8).write(to: logFile, options: [.atomic])
        }

        let fired = await counter.waitForCount(atLeast: 1, timeout: .seconds(5))
        #expect(fired == true)

        // Wait briefly to ensure burst was coalesced rather than firing 5 separate times.
        try? await Task.sleep(for: .milliseconds(300))
        let countAfterBurst = await counter.currentCount()
        #expect(countAfterBurst >= 1)
        #expect(countAfterBurst <= 2)

        watcher.stop()
    }
}
