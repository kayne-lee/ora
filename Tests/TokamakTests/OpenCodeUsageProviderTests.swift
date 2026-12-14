import Foundation
import SQLite3
import Testing
@testable import TokamakCore

@Suite("OpenCodeUsageProviderTests")
struct OpenCodeUsageProviderTests {
    private struct MockHTTP: HTTPClient {
        var handler: @Sendable (URLRequest) throws -> (Int, Data)
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (code, data) = try handler(request)
            return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    private static let body = #"{"usage":{"rolling":{"status":"ok","percent":12,"resetsAt":"2026-12-14T08:58:36.084Z"},"weekly":{"status":"ok","percent":34,"resetsAt":"2026-12-21T00:00:00.000Z"},"monthly":{"status":"ok","percent":56,"resetsAt":"2027-01-14T03:51:50.000Z"}}}"#

    private static func fetch(
        token: String? = "AT",
        _ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)
    ) async -> AccountUsage {
        let http = MockHTTP(handler: handler)
        let account = ConnectedAccount(service: .opencode)
        return await OpenCodeUsageProvider(http: http, accessToken: { _ in token })
            .fetchUsage(for: account, now: Date(timeIntervalSince1970: 1_797_220_000))
    }

    @Test("Maps rolling, weekly and monthly percentages to windows and sends the bearer token")
    func mapsWindows() async throws {
        let seen = Seen()
        let usage = await Self.fetch { request in
            seen.set(request)
            return (200, Data(Self.body.utf8))
        }
        #expect(usage.status == .ok)
        #expect(usage.windows.map(\.id) == ["rolling", "weekly", "monthly"])
        #expect(usage.windows.map(\.label) == ["5-hour", "Weekly", "Monthly"])
        #expect(usage.windows.map(\.usedPercent) == [12, 34, 56])
        #expect(usage.windows.map(\.windowMinutes) == [300, 10080, 43200])
        let resets = usage.windows.compactMap(\.resetsAt).map(\.timeIntervalSince1970)
        #expect(resets.count == 3)
        #expect(abs(resets[0] - 1_797_238_716.084) < 0.001)
        #expect(abs(resets[1] - 1_797_811_200) < 0.001)
        #expect(abs(resets[2] - 1_799_898_710) < 0.001)
        let request = try #require(seen.get())
        #expect(request.url?.absoluteString == "https://opencode.ai/zen/go/v1/usage")
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer AT")
    }

    @Test("Missing token asks the person to run opencode")
    func missingToken() async {
        let usage = await Self.fetch(token: nil) { _ in (200, Data(Self.body.utf8)) }
        #expect(usage.status == .signInAgain(hint: "Run opencode to sign in"))
    }

    @Test("401 and 403 ask to sign in, 429 is rate limited, other errors and bad JSON are unavailable")
    func httpErrors() async {
        #expect(await Self.fetch { _ in (401, Data()) }.status == .signInAgain(hint: "Run opencode to sign in"))
        #expect(await Self.fetch { _ in (403, Data()) }.status == .signInAgain(hint: "Run opencode to sign in"))
        #expect(await Self.fetch { _ in (429, Data()) }.status == .rateLimited)
        #expect(await Self.fetch { _ in (500, Data()) }.status == .unavailable("OpenCode usage failed"))
        #expect(await Self.fetch { _ in (200, Data("{}".utf8)) }.status == .unavailable("Unexpected response"))
    }

    @Test("Network failure is unavailable")
    func networkFailure() async {
        let usage = await Self.fetch { _ in throw URLError(.notConnectedToInternet) }
        #expect(usage.status == .unavailable("Couldn't reach OpenCode. Check your connection."))
    }

    @Test("Reads the active OpenCode OAuth token from a read-only database")
    func readsToken() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tokamak-openprov-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("opencode.db")

        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close_v2(db) }
        #expect(sqlite3_exec(db, """
            CREATE TABLE credential (id text PRIMARY KEY, integration_id text, label text, value text, active integer, time_updated integer);
            INSERT INTO credential VALUES ('a', 'opencode', 'Personal', '{"type":"oauth","access":"AT"}', 1, 2);
            INSERT INTO credential VALUES ('b', 'opencode', 'Old', '{"type":"oauth","access":"OLD"}', 0, 1);
            """, nil, nil, nil) == SQLITE_OK)

        #expect(OpenCodeUsageProvider.readAccessToken(configDirectory: dir.path) == "AT")
        #expect(OpenCodeUsageProvider.databaseURL(for: dir.path).lastPathComponent == "opencode.db")
    }

    @Test("discover checks the saved login without needing the network")
    func discover() async {
        let provider = OpenCodeUsageProvider(
            http: MockHTTP { _ in (401, Data()) },
            accessToken: { _ in "AT" }
        )
        #expect(await provider.discover(configDirectory: nil) == DiscoveredLogin())
        let signedOut = OpenCodeUsageProvider(
            http: MockHTTP { _ in (200, Data(Self.body.utf8)) },
            accessToken: { _ in nil }
        )
        #expect(await signedOut.discover(configDirectory: nil) == nil)
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URLRequest?
    func set(_ request: URLRequest) { lock.withLock { value = request } }
    func get() -> URLRequest? { lock.withLock { value } }
}
