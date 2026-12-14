import Foundation
import Testing
@testable import TokamakCore

private final class MockHTTP: HTTPClient, @unchecked Sendable {
    var responses: [String: (Int, String)]
    private(set) var requests: [URLRequest] = []
    init(_ responses: [String: (Int, String)]) { self.responses = responses }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let key = request.url!.absoluteString.components(separatedBy: ":").last!
        let (status, body) = responses[key] ?? (404, "{}")
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite("GeminiUsageProvider")
struct GeminiUsageProviderTests {
    static let load = #"{"cloudaicompanionProject":"proj-1","currentTier":{"id":"free-tier","name":"Gemini Code Assist for individuals"}}"#
    static let quota = #"{"buckets":[{"modelId":"gemini-2.5-pro","tokenType":"REQUESTS","remainingFraction":0.9,"resetTime":"2026-12-14T08:00:00Z"},{"modelId":"gemini-2.5-flash","tokenType":"REQUESTS","remainingFraction":0.5,"resetTime":"2026-12-14T08:00:00Z"}]}"#

    private func home(expiry: Double?) throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = home.appendingPathComponent(".gemini")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let exp = expiry.map { #","expiry_date":\#(Int64($0))"# } ?? ""
        try Data(#"{"access_token":"t"\#(exp)}"#.utf8).write(to: dir.appendingPathComponent("oauth_creds.json"))
        try Data(#"{"active":"me@gmail.com"}"#.utf8).write(to: dir.appendingPathComponent("google_accounts.json"))
        return home
    }

    private func run(_ http: MockHTTP, expiry: Double?) async throws -> AccountUsage {
        let provider = GeminiUsageProvider(http: http, homeDirectory: try home(expiry: expiry))
        return await provider.fetchUsage(for: ConnectedAccount(service: .gemini), now: Date())
    }

    private var future: Double { (Date().timeIntervalSince1970 + 3600) * 1000 }

    @Test func parsesBuckets() async throws {
        let http = MockHTTP(["loadCodeAssist": (200, Self.load), "retrieveUserQuota": (200, Self.quota)])
        let usage = try await run(http, expiry: future)
        #expect(usage.status == .ok)
        #expect(usage.email == "me@gmail.com")
        #expect(usage.plan == "Free")
        #expect(usage.windows.map(\.id) == ["gemini-2.5-pro", "gemini-2.5-flash"])
        #expect(usage.windows.map(\.label) == ["Daily · 2.5 Pro", "Daily · 2.5 Flash"])
        #expect(usage.windows.map(\.usedPercent) == [10, 50])
        #expect(usage.windows.map(\.windowMinutes) == [1440, 1440])
        #expect(usage.windows[0].resetsAt != nil)
        let body = String(decoding: http.requests.last!.httpBody!, as: UTF8.self)
        #expect(body.contains(#""project":"proj-1""#))
    }

    @Test func expiredOrMissingExpiryMeansSignIn() async throws {
        for expiry in [Date().timeIntervalSince1970 * 1000 - 1000, nil] {
            let http = MockHTTP([:])
            let usage = try await run(http, expiry: expiry)
            #expect(usage.status == .signInAgain(hint: "Run gemini to sign in again"))
            #expect(http.requests.isEmpty)
        }
    }

    @Test func unauthorizedMeansSignIn() async throws {
        let usage = try await run(MockHTTP(["loadCodeAssist": (401, "{}")]), expiry: future)
        #expect(usage.status == .signInAgain(hint: "Run gemini to sign in again"))
    }

    @Test func rateLimited() async throws {
        let usage = try await run(MockHTTP(["loadCodeAssist": (200, Self.load), "retrieveUserQuota": (429, "{}")]), expiry: future)
        #expect(usage.status == .rateLimited)
    }

    @Test func emptyBucketsUnavailable() async throws {
        let usage = try await run(MockHTTP(["loadCodeAssist": (200, Self.load), "retrieveUserQuota": (200, #"{"buckets":[]}"#)]), expiry: future)
        #expect(usage.status == .unavailable("Gemini doesn't report limits for this account"))
    }
}
