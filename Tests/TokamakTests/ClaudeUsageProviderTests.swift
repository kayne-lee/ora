import Foundation
import Testing
@testable import TokamakCore

private final class StubHTTP: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    let status: Int
    let body: Data

    init(status: Int = 200, body: String) {
        self.status = status
        self.body = Data(body.utf8)
    }

    var requests: [URLRequest] { lock.withLock { _requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _requests.append(request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}

private final class ServiceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _services: [String] = []
    var services: [String] { lock.withLock { _services } }
    func record(_ service: String) { lock.withLock { _services.append(service) } }
}

@Suite("ClaudeUsageProvider")
struct ClaudeUsageProviderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func credentials(expiresInSeconds: Double = 3600) -> Data {
        let ms = Int((now.timeIntervalSince1970 + expiresInSeconds) * 1000)
        return Data(#"{"claudeAiOauth":{"accessToken":"t","expiresAt":\#(ms),"subscriptionType":"max"}}"#.utf8)
    }

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"emailAddress":"me@x.com"}}"#.utf8)
            .write(to: home.appendingPathComponent(".claude.json"))
        return home
    }

    private func provider(
        http: StubHTTP = StubHTTP(body: "{}"),
        keychain: Data? = nil,
        home: URL,
        recorder: ServiceRecorder = ServiceRecorder()
    ) -> ClaudeUsageProvider {
        ClaudeUsageProvider(http: http, readKeychain: { service in recorder.record(service); return keychain }, homeDirectory: home)
    }

    private let okBody = """
    {"five_hour":{"utilization":88.0,"resets_at":"2026-12-13T22:00:00+00:00"},
     "seven_day":{"utilization":42.0,"resets_at":"2026-12-18T00:00:00+00:00"},"seven_day_opus":null}
    """

    @Test func parsesWindowsEmailAndPlan() async throws {
        let http = StubHTTP(body: okBody)
        let usage = await provider(http: http, keychain: credentials(), home: try makeHome())
            .fetchUsage(for: ConnectedAccount(service: .claude), now: now)
        #expect(usage.status == .ok)
        #expect(usage.email == "me@x.com")
        #expect(usage.plan == "Max")
        #expect(usage.windows.map(\.id) == ["five_hour", "seven_day"])
        #expect(usage.windows.map(\.label) == ["5-hour", "Weekly"])
        #expect(usage.windows.map(\.usedPercent) == [88, 42])
        #expect(usage.windows.map(\.windowMinutes) == [300, 10080])
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_797_199_200))
        let request = try #require(http.requests.first)
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
        #expect(request.timeoutInterval == 20)
    }

    @Test func modelSpecificWeeklyWindows() async throws {
        let body = """
        {"five_hour":null,"seven_day":null,
         "seven_day_opus":{"utilization":10,"resets_at":"2026-12-18T00:00:00.123+00:00"},
         "seven_day_sonnet":{"utilization":20,"resets_at":null}}
        """
        let usage = await provider(http: StubHTTP(body: body), keychain: credentials(), home: try makeHome())
            .fetchUsage(for: ConnectedAccount(service: .claude), now: now)
        #expect(usage.windows.map(\.label) == ["Weekly (Opus)", "Weekly (Sonnet)"])
        #expect(usage.windows.map(\.windowMinutes) == [10080, 10080])
        #expect(usage.windows[0].resetsAt != nil)
        #expect(usage.windows[1].resetsAt == nil)
    }

    @Test func missingKeychainMeansSignInAgainWithoutHTTP() async throws {
        let http = StubHTTP(body: okBody)
        let usage = await provider(http: http, keychain: nil, home: try makeHome())
            .fetchUsage(for: ConnectedAccount(service: .claude), now: now)
        #expect(usage.status == .signInAgain(hint: "Run claude to sign in again"))
        #expect(http.requests.isEmpty)
    }

    @Test func expiredTokenMeansSignInAgainWithoutHTTP() async throws {
        let http = StubHTTP(body: okBody)
        let usage = await provider(http: http, keychain: credentials(expiresInSeconds: -60), home: try makeHome())
            .fetchUsage(for: ConnectedAccount(service: .claude), now: now)
        #expect(usage.status == .signInAgain(hint: "Run claude to sign in again"))
        #expect(http.requests.isEmpty)
    }

    @Test func httpFailuresMapToStatuses() async throws {
        let home = try makeHome()
        func status(_ code: Int, _ body: String) async -> AccountStatus {
            await provider(http: StubHTTP(status: code, body: body), keychain: credentials(), home: home)
                .fetchUsage(for: ConnectedAccount(service: .claude), now: now).status
        }
        #expect(await status(401, "{}") == .signInAgain(hint: "Run claude to sign in again"))
        #expect(await status(429, "{}") == .rateLimited)
        #expect(await status(200, "<html>nope</html>") == .unavailable("Unexpected response"))
        #expect(await status(500, "{}") == .unavailable("HTTP 500"))
    }

    @Test func discoverReadsEmailAndPlan() async throws {
        let home = try makeHome()
        let found = await provider(keychain: credentials(), home: home).discover(configDirectory: nil)
        #expect(found == DiscoveredLogin(email: "me@x.com", plan: "Max"))
        #expect(await provider(keychain: nil, home: home).discover(configDirectory: nil) == nil)
    }

    @Test func customFolderUsesItsOwnFileAndKeychainService() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"emailAddress":"work@x.com"}}"#.utf8).write(to: folder.appendingPathComponent(".claude.json"))
        let recorder = ServiceRecorder()
        let found = await provider(keychain: credentials(), home: try makeHome(), recorder: recorder)
            .discover(configDirectory: folder.path)
        #expect(found?.email == "work@x.com")
        #expect(recorder.services == [ClaudeUsageProvider.keychainService(configDirectory: folder.path)])
        #expect(recorder.services != ["Claude Code-credentials"])
    }

    @Test func keychainServiceNames() {
        #expect(ClaudeUsageProvider.keychainService(configDirectory: nil) == "Claude Code-credentials")
        // sha256("/tmp/cc-work") first 8 hex chars
        #expect(ClaudeUsageProvider.keychainService(configDirectory: "/tmp/cc-work").hasPrefix("Claude Code-credentials-"))
        #expect(ClaudeUsageProvider.keychainService(configDirectory: "/tmp/cc-work").count == "Claude Code-credentials-".count + 8)
    }
}
