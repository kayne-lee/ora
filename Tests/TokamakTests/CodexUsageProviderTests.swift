import Foundation
import Testing
@testable import TokamakCore

@Suite("CodexUsageProviderTests")
struct CodexUsageProviderTests {
    private struct MockHTTP: HTTPClient {
        var handler: @Sendable (URLRequest) throws -> (Int, Data)
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (code, data) = try handler(request)
            return (data, HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    private static let fixtureNow = Date(timeIntervalSince1970: 1_797_184_800)
    private static let body = #"{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":26,"limit_window_seconds":18000,"reset_at":1797220000},"secondary_window":{"used_percent":76,"limit_window_seconds":604800,"reset_at":1797600000}}}"#

    private static func jwt(email: String) -> String {
        let payload = Data(#"{"email":"\#(email)"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "h.\(payload).s"
    }

    private static func defaultAuth() -> String {
        #"{"tokens":{"access_token":"AT","account_id":"ACC","id_token":"\#(jwt(email: "a@b.com"))"}}"#
    }

    /// Makes a codex folder; `auth` nil writes no auth.json.
    private static func folder(auth: String? = defaultAuth(), logs: Bool = false) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tokamak-codexprov-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let auth { try Data(auth.utf8).write(to: dir.appendingPathComponent("auth.json")) }
        if logs {
            let day = dir.appendingPathComponent("sessions/2026/12/13", isDirectory: true)
            try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
            let fixture = try #require(Bundle.module.url(forResource: "codex_sample", withExtension: "jsonl", subdirectory: "Fixtures"))
            let file = day.appendingPathComponent("rollout.jsonl")
            try FileManager.default.copyItem(at: fixture, to: file)
            // fallback reads recent logs, so match the fixture clock
            try FileManager.default.setAttributes([.modificationDate: Self.fixtureNow], ofItemAtPath: file.path)
        }
        return dir
    }

    private static func fetch(_ dir: URL, _ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) async -> AccountUsage {
        let account = ConnectedAccount(service: .codex, configDirectory: dir.path)
        return await CodexUsageProvider(http: MockHTTP(handler: handler)).fetchUsage(for: account, now: Self.fixtureNow)
    }

    @Test("Live response maps to windows, plan, email and sends headers")
    func liveOK() async throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let seen = Seen()
        let usage = await Self.fetch(dir) { req in seen.set(req); return (200, Data(Self.body.utf8)) }
        #expect(usage.status == .ok)
        #expect(usage.plan == "Plus")
        #expect(usage.email == "a@b.com")
        #expect(usage.windows == [
            RateLimitWindow(id: "primary", label: "5-hour", usedPercent: 26, windowMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1_797_220_000)),
            RateLimitWindow(id: "secondary", label: "Weekly", usedPercent: 76, windowMinutes: 10080, resetsAt: Date(timeIntervalSince1970: 1_797_600_000)),
        ])
        let req = try #require(seen.get())
        #expect(req.url?.absoluteString == "https://chatgpt.com/backend-api/wham/usage")
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer AT")
        #expect(req.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "ACC")
    }

    @Test("Null secondary window and odd window length")
    func oddWindows() async throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let b = #"{"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":5,"limit_window_seconds":7200,"reset_at":1},"secondary_window":null}}"#
        let usage = await Self.fetch(dir) { _ in (200, Data(b.utf8)) }
        #expect(usage.windows.map(\.label) == ["2-hour"])
        let month = #"{"rate_limit":{"primary_window":{"used_percent":5,"limit_window_seconds":2592000,"reset_at":1}}}"#
        #expect(await Self.fetch(dir) { _ in (200, Data(month.utf8)) }.windows.map(\.label) == ["30-day"])
    }

    @Test("Missing auth.json or access_token asks to sign in")
    func noAuth() async throws {
        for auth in [nil, #"{"tokens":{}}"#] as [String?] {
            let dir = try Self.folder(auth: auth)
            defer { try? FileManager.default.removeItem(at: dir) }
            let usage = await Self.fetch(dir) { _ in (200, Data(Self.body.utf8)) }
            #expect(usage.status == .signInAgain(hint: "Run codex login"))
        }
    }

    @Test("HTTP 401 asks to sign in, 429 is rate limited")
    func httpErrors() async throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await Self.fetch(dir) { _ in (401, Data()) }.status == .signInAgain(hint: "Run codex login"))
        #expect(await Self.fetch(dir) { _ in (429, Data()) }.status == .rateLimited)
    }

    @Test("Network error falls back to logs, or is unavailable without them")
    func fallback() async throws {
        let withLogs = try Self.folder(logs: true)
        let noLogs = try Self.folder()
        defer { try? FileManager.default.removeItem(at: withLogs); try? FileManager.default.removeItem(at: noLogs) }
        let down: @Sendable (URLRequest) throws -> (Int, Data) = { _ in throw URLError(.notConnectedToInternet) }
        let a = await Self.fetch(withLogs, down)
        #expect(a.status == .ok)
        #expect(a.windows.map(\.usedPercent) == [28, 9])
        #expect(a.windows.map(\.label) == ["5-hour", "Weekly"])
        #expect(await Self.fetch(noLogs, down).status == .unavailable("Couldn't reach Codex"))
    }

    @Test("discover reads email from id_token without network; default folder is home/.codex")
    func discover() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("tokamak-home-\(UUID().uuidString)", isDirectory: true)
        let dir = home.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"tokens":{"access_token":"AT","id_token":"\#(Self.jwt(email: "x@y.com"))"}}"#.utf8).write(to: dir.appendingPathComponent("auth.json"))
        defer { try? FileManager.default.removeItem(at: home) }
        let provider = CodexUsageProvider(http: MockHTTP { _ in throw URLError(.cannotConnectToHost) }, homeDirectory: home)
        #expect(await provider.discover(configDirectory: nil) == DiscoveredLogin(email: "x@y.com", plan: nil))
        #expect(await provider.discover(configDirectory: home.appendingPathComponent("nope").path) == nil)
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var req: URLRequest?
    func set(_ r: URLRequest) { lock.withLock { req = r } }
    func get() -> URLRequest? { lock.withLock { req } }
}
