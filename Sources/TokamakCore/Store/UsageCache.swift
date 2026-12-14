import Foundation

/// Persists the most recent `UsageDashboard` as a small JSON file so the menu bar
/// can render immediately on launch before log scanning finishes.
public struct UsageCache: Sendable {
    public let cacheURL: URL

    public static var defaultCacheURL: URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)

        return appSupport
            .appendingPathComponent("Tokamak", isDirectory: true)
            .appendingPathComponent("usage-cache.json", isDirectory: false)
    }

    public init(cacheURL: URL = UsageCache.defaultCacheURL) {
        self.cacheURL = cacheURL
    }

    /// Loads the cached snapshot from disk, returning `nil` if the cache is missing,
    /// unreadable, or contains corrupted JSON.
    public func load() -> UsageDashboard? {
        guard let data = try? Data(contentsOf: cacheURL) else {
            return nil
        }

        let decoder = JSONDecoder()
        return try? decoder.decode(UsageDashboard.self, from: data)
    }

    /// Atomically writes `snapshot` to disk, silently failing if the cache directory
    /// cannot be created or written.
    public func save(_ snapshot: UsageDashboard) {
        let directory = cacheURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            let data = try encoder.encode(snapshot)
            try data.write(to: cacheURL, options: [.atomic])
        } catch {
            // Soft-fail: cache persistence is best-effort and never crashes the app.
        }
    }
}
