# OpenCode Integration + Settings QA Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show OpenCode's real rate limits in Tokamak, keep the menu bar to a ring only, and fix four Settings bugs.

**Architecture:** OpenCode saves an OAuth access token in its local `opencode.db`. A new `AccountUsageProvider` reads that token read-only and calls the official `https://opencode.ai/zen/go/v1/usage` endpoint, mapping its rolling/weekly/monthly percentages to `RateLimitWindow`s. The menu bar percentage feature and its preference are deleted. Settings fixes are limited to the four issues found in QA.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, SQLite3 (system), URLSession.

**Spec:** `docs/superpowers/specs/2026-12-13-opencode-and-settings-qa-design.md` (written as part of this plan commit; the conversation is the design source).

## Global Constraints

- No third-party dependencies (PRD §7).
- Read-only access to OpenCode data: never write to `~/.local/share/opencode`, its `-wal`, or `-shm`.
- Never read or display prompt/message content, only usage metadata.
- Keep the existing `AccountUsageProvider`, `AccountUsage`, and `RateLimitWindow` interfaces.
- macOS 26 deployment target; Swift 6 strict concurrency.
- Tests use Swift Testing (`@Suite`, `@Test`, `#expect`).

## Review Focus

- OpenCode token missing or stale: the card must say to run `opencode`, not crash or show 0%.
- OpenCode HTTP failures (401/403/429/500/malformed body): each maps to a sane status.
- Old preferences JSON on disk still loads after removing `showPercentInMenuBar`.
- Rename started then abandoned by clicking elsewhere: text left unchanged, no stuck field.
- Enabling alerts without macOS permission: toggle must not stay on silently.

---

### Task 1: OpenCode account provider and app registration

**Files:**
- Create: `Sources/TokamakCore/Accounts/Providers/OpenCodeUsageProvider.swift`
- Create: `Tests/TokamakTests/OpenCodeUsageProviderTests.swift`
- Modify: `Sources/TokamakCore/Accounts/AccountModels.swift`
- Modify: `Sources/Tokamak/TokamakApp.swift`
- Modify: `Sources/Tokamak/Views/ServiceLogo.swift`
- Modify: `Sources/Tokamak/Views/Settings/AddAccountSheet.swift`
- Modify: `Sources/Tokamak/Views/PopoverView.swift`

**Interfaces:**
- Consumes: `AccountUsageProvider`, `AccountService`, `ConnectedAccount`, `AccountUsage`, `RateLimitWindow`, `AccountStatus`, `DiscoveredLogin`, `HTTPClient`, `ReadOnlySQLite`.
- Produces:
  - `AccountService.opencode` (raw value `"opencode"`, display name `"OpenCode"`, default folder `~/.local/share/opencode`, no custom folder).
  - `AccountService.cliName: String` (used by `AddAccountSheet`).
  - `OpenCodeUsageProvider.init(http:baseURL:accessToken:)` where `accessToken: @Sendable (String?) -> String?` receives `account.configDirectory`.
  - `OpenCodeUsageProvider.readAccessToken(configDirectory: String?) -> String?` (static, testable).
  - `OpenCodeUsageProvider.databaseURL(for: String?) -> URL` (static, testable).

- [ ] **Step 1: Write the failing provider tests**

Create `Tests/TokamakTests/OpenCodeUsageProviderTests.swift`:

```swift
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
        #expect(usage.windows == [
            RateLimitWindow(id: "rolling", label: "5-hour", usedPercent: 12, windowMinutes: 300,
                            resetsAt: Date(timeIntervalSince1970: 1_797_238_716.084)),
            RateLimitWindow(id: "weekly", label: "Weekly", usedPercent: 34, windowMinutes: 10080,
                            resetsAt: Date(timeIntervalSince1970: 1_797_811_200)),
            RateLimitWindow(id: "monthly", label: "Monthly", usedPercent: 56, windowMinutes: 43200,
                            resetsAt: Date(timeIntervalSince1970: 1_799_898_710)),
        ])
        let request = try #require(seen.get())
        #expect(request.url?.absoluteString == "https://opencode.ai/zen/go/v1/usage")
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
        #expect(usage.status == .unavailable("Couldn't reach OpenCode"))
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
            CREATE TABLE credential (id text PRIMARY KEY, integration_id text, label text, value text, active integer);
            INSERT INTO credential VALUES ('a', 'opencode', 'Personal', '{"type":"oauth","access":"AT"}', 1);
            INSERT INTO credential VALUES ('b', 'opencode', 'Old', '{"type":"oauth","access":"OLD"}', 0);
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
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `swift test --filter OpenCodeUsageProviderTests`
Expected: FAIL, `cannot find 'OpenCodeUsageProvider' in scope`.

- [ ] **Step 3: Add the OpenCode service case and CLI name**

In `Sources/TokamakCore/Accounts/AccountModels.swift`:
- Add `case opencode` to `AccountService` after `grok`.
- `displayName`: `case .opencode: return "OpenCode"`.
- `defaultConfigDirectory`: `case .opencode: return home.appendingPathComponent(".local/share/opencode", isDirectory: true)`.
- `supportsCustomFolder`: return false for `grok`, `gemini`, and `opencode`.
- Add:
```swift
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
```

- [ ] **Step 4: Implement the provider**

Create `Sources/TokamakCore/Accounts/Providers/OpenCodeUsageProvider.swift`:

```swift
import Foundation
import SQLite3

// Reads the OAuth token OpenCode already saved in <data>/opencode.db (read-only) and calls the
// official Go usage endpoint: GET https://opencode.ai/zen/go/v1/usage
// -> {"usage":{"rolling":{"percent":12,"resetsAt":"..."},"weekly":{...},"monthly":{...}}}
// The token is read-only; Tokamak never refreshes or writes it.
public struct OpenCodeUsageProvider: AccountUsageProvider {
    public let service = AccountService.opencode

    private let http: HTTPClient
    private let baseURL: URL
    private let accessToken: @Sendable (String?) -> String?

    public init(
        http: HTTPClient = URLSession.shared,
        baseURL: URL = URL(string: "https://opencode.ai/zen/go/v1/usage")!,
        accessToken: @escaping @Sendable (String?) -> String? = OpenCodeUsageProvider.readAccessToken
    ) {
        self.http = http
        self.baseURL = baseURL
        self.accessToken = accessToken
    }

    /// A saved login is enough to add the account; the first fetch reports network or sign-in problems.
    public func discover(configDirectory: String?) async -> DiscoveredLogin? {
        accessToken(configDirectory) == nil ? nil : DiscoveredLogin()
    }

    public func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage {
        func result(_ status: AccountStatus, _ windows: [RateLimitWindow] = []) -> AccountUsage {
            AccountUsage(account: account, windows: windows, status: status, fetchedAt: now)
        }
        guard let token = accessToken(account.configDirectory) else {
            return result(.signInAgain(hint: "Run opencode to sign in"))
        }
        var request = URLRequest(url: baseURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let output: (Data, HTTPURLResponse)
        do { output = try await http.send(request) } catch {
            return result(.unavailable("Couldn't reach OpenCode"))
        }
        switch output.1.statusCode {
        case 200: break
        case 401, 403: return result(.signInAgain(hint: "Run opencode to sign in"))
        case 429: return result(.rateLimited)
        default: return result(.unavailable("OpenCode usage failed"))
        }
        guard let json = try? JSONSerialization.jsonObject(with: output.0) as? [String: Any],
              let usage = json["usage"] as? [String: Any]
        else { return result(.unavailable("Unexpected response")) }

        let specs: [(String, String, Int)] = [
            ("rolling", "5-hour", 300),
            ("weekly", "Weekly", 10080),
            ("monthly", "Monthly", 43200),
        ]
        let windows = specs.compactMap { key, label, minutes -> RateLimitWindow? in
            guard let window = usage[key] as? [String: Any],
                  let percent = (window["percent"] as? NSNumber)?.doubleValue
            else { return nil }
            return RateLimitWindow(
                id: key, label: label, usedPercent: percent, windowMinutes: minutes,
                resetsAt: Self.parseDate(window["resetsAt"] as? String))
        }
        return windows.isEmpty ? result(.unavailable("Unexpected response")) : result(.ok, windows: windows)
    }

    public static func databaseURL(for configDirectory: String?) -> URL {
        let directory = configDirectory.map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)
        } ?? AccountService.opencode.defaultConfigDirectory!
        return directory.appendingPathComponent("opencode.db", isDirectory: false)
    }

    public static func readAccessToken(configDirectory: String?) -> String? {
        let dbURL = databaseURL(for: configDirectory)
        let token = ReadOnlySQLite.withConnection(to: dbURL) { db -> String? in
            let sql = """
            SELECT json_extract(value, '$.access') FROM credential
            WHERE integration_id = 'opencode' AND active = 1
            ORDER BY time_updated DESC LIMIT 1
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
            let value = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        return token ?? nil
    }

    static func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(raw, strategy: Date.ISO8601FormatStyle()))
    }
}
```

- [ ] **Step 5: Run the provider tests**

Run: `swift test --filter OpenCodeUsageProviderTests`
Expected: PASS.

- [ ] **Step 6: Register the provider and the visual entry points**

`Sources/Tokamak/TokamakApp.swift` — add `OpenCodeUsageProvider()` to the `providers` array:
```swift
let providers: [any AccountUsageProvider] = [
    ClaudeUsageProvider(), CodexUsageProvider(), AgyUsageProvider(), GrokUsageProvider(), OpenCodeUsageProvider(),
]
```

`Sources/Tokamak/Views/ServiceLogo.swift`:
- Add:
```swift
private var symbolName: String? {
    service == .opencode ? "chevron.left.forwardslash.chevron.right" : nil
}
```
- In `body`, before the image branch:
```swift
if let symbolName {
    Image(systemName: symbolName)
        .font(.system(size: size * 0.5, weight: .semibold))
}
```

`Sources/Tokamak/Views/Settings/AddAccountSheet.swift`:
- `subtitle`: `case .opencode: return "Rate limits via OpenCode CLI"`.
- `notFound` text: replace `Run \(service.rawValue) and sign in` with `Run \(service.cliName) and sign in`.
- The `.foundText` stays generic.

`Sources/Tokamak/Views/PopoverView.swift`:
- Empty card copy: `"Tokamak reads the login your Claude, Codex, Antigravity, Grok or OpenCode CLI already saved."`

- [ ] **Step 7: Run the full suite and build**

Run: `swift test`
Expected: PASS (all existing tests plus new provider tests).

Run: `swift build`
Expected: build complete, no warnings about the new code.

- [ ] **Step 8: Commit**

```bash
git add Sources/TokamakCore/Accounts/AccountModels.swift \
        Sources/TokamakCore/Accounts/Providers/OpenCodeUsageProvider.swift \
        Sources/Tokamak/TokamakApp.swift \
        Sources/Tokamak/Views/ServiceLogo.swift \
        Sources/Tokamak/Views/Settings/AddAccountSheet.swift \
        Sources/Tokamak/Views/PopoverView.swift \
        Tests/TokamakTests/OpenCodeUsageProviderTests.swift
git commit -m "feat: OpenCode usage limits via saved OAuth login"
```

---

### Task 2: Menu bar ring only, plus Settings QA fixes

**Files:**
- Modify: `Sources/Tokamak/Views/MenuBarLabelView.swift`
- Modify: `Sources/Tokamak/Views/PreviewFixtures.swift`
- Modify: `Sources/Tokamak/TokamakApp.swift` (label call site and display preferences only)
- Modify: `Sources/TokamakCore/Store/UsageStore.swift`
- Modify: `Sources/TokamakCore/Store/TokamakSettings.swift`
- Modify: `Sources/Tokamak/Views/Settings/GeneralPane.swift`
- Modify: `Sources/Tokamak/Views/Settings/AccountsPane.swift`
- Modify: `Sources/Tokamak/Views/Settings/AlertsPane.swift`
- Test: `Tests/TokamakTests/SettingsTests.swift`

**Interfaces:**
- Produces: `MenuBarLabelView(dashboard:)` (no `showPercent` argument).
- Produces: `TokamakPreferences` without `showPercentInMenuBar`.
- Consumes: `NotificationDelivery.requestAuthorizationIfNeeded() async -> Bool`.

- [ ] **Step 1: Write the failing preferences test**

In `Tests/TokamakTests/SettingsTests.swift`, replace the `showPercentInMenuBar` assertions and add a legacy-decode test:

```swift
@Test("TokamakSettings loads old preferences that still contain showPercentInMenuBar")
@MainActor
func legacyPreferencesDecode() throws {
    let test = TestDefaults()
    defer { test.remove() }
    let legacy = #"{"showPercentInMenuBar":false,"refreshIntervalSeconds":120,"notificationsEnabled":true}"#
    test.defaults.set(Data(legacy.utf8), forKey: TokamakSettings.preferencesStorageKey)

    let settings = TokamakSettings(userDefaults: test.defaults)
    #expect(settings.preferences.refreshIntervalSeconds == 120)
    #expect(settings.preferences.notificationsEnabled == true)
}
```

Update the existing persistence test to remove all `showPercentInMenuBar` lines.

- [ ] **Step 2: Run the test and confirm it fails**

Run: `swift test --filter SettingsTests`
Expected: FAIL to compile because `showPercentInMenuBar` no longer exists after the next step; run this after Step 3 to see the intended red/green. (The field exists now, so the legacy test passes; the compile break comes from the test edits.)

- [ ] **Step 3: Remove the menu bar percentage feature**

`Sources/Tokamak/Views/MenuBarLabelView.swift` — remove `let showPercent`, remove the `Text("\(lowest)%")` block, and keep the accessibility label:
```swift
struct MenuBarLabelView: View {
    let dashboard: UsageDashboard
    // ... icon and tint unchanged ...

    var body: some View {
        let lowest = dashboard.lowestPercentLeft.map { Int($0) }
        Image(nsImage: Self.icon)
            .foregroundStyle(tint)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(lowest.map { "Tokamak, lowest \($0) percent left" } ?? "Tokamak")
    }
}
```

`Sources/Tokamak/TokamakApp.swift`:
- `MenuBarLabelView(dashboard: store.dashboard)`.
- In `applyDisplayPreferences`, delete `store.showPercentInMenuBar = prefs.showPercentInMenuBar`.

`Sources/TokamakCore/Store/UsageStore.swift` — delete `public var showPercentInMenuBar: Bool = true`.

`Sources/TokamakCore/Store/TokamakSettings.swift`:
- Delete `showPercentInMenuBar` from the struct, `CodingKeys`, the initializer parameter and assignment, the decode line, the encode line, and `sanitized()`.
- Keep the decoder's `decodeIfPresent` behavior for the remaining fields so old JSON still loads; extra keys are ignored by `JSONDecoder` automatically.

`Sources/Tokamak/Views/Settings/GeneralPane.swift` — delete the Toggle line.

`Sources/Tokamak/Views/PreviewFixtures.swift` — `MenuBarLabelView(dashboard: PreviewFixtures.dashboard)`.

- [ ] **Step 4: Fix the Settings QA bugs**

`GeneralPane.swift` — include the 10-second value the store already allows:
```swift
private static let refreshOptions: [(seconds: Double, title: String)] = [
    (10, "10 seconds"), (30, "30 seconds"), (60, "1 minute"), (120, "2 minutes"), (300, "5 minutes")
]
```

`AccountsPane.swift` — commit an inline rename on focus loss:
- Add `@FocusState private var focusedRenameID: UUID?`.
- In `row(_:)`, on the rename `TextField`:
```swift
.focused($focusedRenameID, equals: account.id)
.onSubmit { commitRename(account.id) }
.onExitCommand {
    renameText = account.label ?? ""
    renamingID = nil
}
```
- After the TextField, add:
```swift
.onChange(of: focusedRenameID) { old, _ in
    if old == account.id, renamingID == account.id { commitRename(account.id) }
}
```
- In `primaryAction`, commit any in-progress rename, then start focus:
```swift
if let current = renamingID { commitRename(current) }
renameText = account.label ?? ""
renamingID = id
Task { @MainActor in focusedRenameID = id }
```

`AlertsPane.swift` — do not leave the toggle on when permission is denied:
```swift
@State private var permissionDenied = false

private var notificationsBinding: Binding<Bool> {
    Binding(
        get: { settings.preferences.notificationsEnabled },
        set: { enabled in
            settings.preferences.notificationsEnabled = enabled
            permissionDenied = false
            guard enabled else { return }
            Task {
                let granted = await NotificationDelivery.requestAuthorizationIfNeeded()
                if !granted {
                    settings.preferences.notificationsEnabled = false
                    permissionDenied = true
                }
            }
        }
    )
}
```
- In the footer, add below the existing text:
```swift
if permissionDenied {
    Text("Allow Tokamak in System Settings > Notifications to get alerts.")
        .font(.caption)
        .foregroundStyle(.orange)
}
```

- [ ] **Step 5: Run the suite and build**

Run: `swift test`
Expected: PASS.

Run: `swift build`
Expected: build complete.

- [ ] **Step 6: Commit**

```bash
git add Sources/Tokamak/Views/MenuBarLabelView.swift \
        Sources/Tokamak/Views/PreviewFixtures.swift \
        Sources/Tokamak/TokamakApp.swift \
        Sources/TokamakCore/Store/UsageStore.swift \
        Sources/TokamakCore/Store/TokamakSettings.swift \
        Sources/Tokamak/Views/Settings/GeneralPane.swift \
        Sources/Tokamak/Views/Settings/AccountsPane.swift \
        Sources/Tokamak/Views/Settings/AlertsPane.swift \
        Tests/TokamakTests/SettingsTests.swift
git commit -m "fix: ring-only menu bar and settings QA"
```

---

### Task 3: Merge, verify, and open the PR

**Files:** none (integration only).

- [ ] **Step 1: Merge both feature branches into `feat/opencode-settings-qa`**

In the integration worktree:
```bash
git merge --no-ff feat/opencode-usage -m "merge: opencode usage"
git merge --no-ff feat/settings-qa -m "merge: settings QA"
```
Expected: no conflicts. If `TokamakApp.swift` conflicts, keep both changes: the OpenCode provider in the array and the ring-only label call without `showPercent`.

- [ ] **Step 2: Run the full suite and package the app**

```bash
swift test
./scripts/build-app.sh
```
Expected: tests pass; `build/Tokamak.app` is produced.

- [ ] **Step 3: Fresh review**

Dispatch a reviewer subagent on the merged diff. It must check: read-only OpenCode access, token not logged, old preferences decode, rename focus behavior, alerts permission behavior, and no percentage anywhere in the menu bar. Fix what it finds, then re-run `swift test`.

- [ ] **Step 4: Push and open the PR**

```bash
git push -u origin feat/opencode-settings-qa
gh pr create --base main --head feat/opencode-settings-qa \
  --title "Add OpenCode limits, ring-only menu bar, settings QA" \
  --body "..."
```

PR body must include: what changed, the live `GET /zen/go/v1/usage` verification, the settings bugs fixed, test command results, and how to update the installed app (`./scripts/build-app.sh`, quit Tokamak, copy `build/Tokamak.app` to `/Applications`, reopen, then add OpenCode from Settings > Accounts).
