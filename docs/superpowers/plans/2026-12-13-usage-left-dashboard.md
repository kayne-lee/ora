# Usage-left Dashboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn Tokamak into a menu bar dashboard of real "% left" per connected subscription account (Claude, Codex, Gemini, Grok), with a Liquid Glass popover and an Accounts-based Settings.

**Architecture:** One `AccountUsageProvider` per service reads the login its CLI already saved (or runs `grok usage --json`) and calls the service's own usage endpoint. `UsageStore` polls `[ConnectedAccount]` → `[AccountUsage]` in parallel. SwiftUI views render a `UsageDashboard`.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI (macOS 26 Liquid Glass: `glassEffect`, `GlassEffectContainer`), Security.framework (Keychain), Foundation `URLSession`/`Process`, swift-testing.

**Spec:** `docs/superpowers/specs/2026-12-13-usage-left-dashboard-design.md`

## Global Constraints

- `Package.swift` platform: `.macOS(.v26)`.
- Read-only tokens: never refresh, rotate, write or cache a CLI token; re-read on every poll; send a token only to its own service.
- Expired/401 → `.signInAgain(hint:)` with hints exactly: Claude `Run claude to sign in again`, Codex `Run codex login`, Gemini `Run gemini to sign in again`. Grok non-ok → `.unavailable(<status or error>)`.
- 429 → `.unavailable("Rate limited, retrying in 5 min")` and the store skips that account for 300 s.
- One failing account never blocks or blanks the others.
- Severity thresholds reuse `LimitSeverity.from(usedPercent:)` (≥80% used = warning, ≥95% = critical, i.e. ≤20% / ≤5% left).
- UI uses system semantic colors only, so light/dark follows System Settings.
- OpenCode, pricing and in-app sign-in are out of scope.
- Every test runs offline: providers take injected `HTTPClient`, credential readers and process runners.

## Review Focus

1. **Keychain prompt denied / item missing** → Claude account shows `.signInAgain`, no crash, no retry storm. Test in Task 2.
2. **Grok binary not found or hangs** (menu bar apps have no shell `PATH`) → `.unavailable("Grok CLI not found")` / timeout after 15 s. Test in Task 5.
3. **Endpoint returns HTML or unexpected JSON** (login redirect, schema change) → `.unavailable("Unexpected response")`, other accounts still render. Test in Tasks 2–4.
4. **Same login connected twice** (same service + same folder) → `AccountStore.add` returns false. Test in Task 1.
5. **Reset time in the past or missing** → row shows `NN% left` without a reset suffix; no negative durations. Test in Task 6 (`ResetFormatter`).

---

## Execution layout

- **Wave 1 (main session, branch `feat/usage-left-dashboard`):** Task 1. Must merge before wave 2 starts.
- **Wave 2 (parallel, one git worktree + subagent each, branched from Task 1's commit):** Tasks 2, 3, 4, 5, 6.
- **Wave 3 (main session):** merge wave 2, then Task 7.

---

### Task 1: Account models, account store, HTTP seam, store rewire

**Files:**
- Modify: `Package.swift` (platform `.macOS(.v26)`)
- Create: `Sources/TokamakCore/Accounts/AccountModels.swift`
- Create: `Sources/TokamakCore/Accounts/AccountStore.swift`
- Create: `Sources/TokamakCore/Accounts/HTTPClient.swift`
- Modify: `Sources/TokamakCore/Store/UsageStore.swift` (poll accounts instead of log sources)
- Modify: `Sources/TokamakCore/Store/UsageCache.swift` (cache `UsageDashboard`)
- Test: `Tests/TokamakTests/AccountStoreTests.swift`, `Tests/TokamakTests/UsageStoreTests.swift` (rewrite)

**Interfaces — Produces (everyone else builds on these exact names):**

```swift
public enum AccountService: String, Codable, CaseIterable, Sendable, Identifiable {
    case claude, codex, gemini, grok
    public var displayName: String            // "Claude", "Codex", "Gemini", "Grok"
    public var defaultConfigDirectory: URL?   // ~/.claude, ~/.codex, ~/.gemini, nil for grok
    public var supportsCustomFolder: Bool     // false for grok
}
public struct ConnectedAccount: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID; public var service: AccountService
    public var configDirectory: String?; public var label: String?
}
public enum AccountStatus: Codable, Sendable, Equatable {
    case ok, signInAgain(hint: String), unavailable(String)
}
public struct AccountUsage: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID { account.id }
    public var account: ConnectedAccount; public var email: String?; public var plan: String?
    public var windows: [RateLimitWindow]; public var status: AccountStatus; public var fetchedAt: Date
    public var lowestPercentLeft: Double?     // min(100 - usedPercent) over windows; nil if none
    public var severity: LimitSeverity        // from max usedPercent; .normal if none
}
public struct DiscoveredLogin: Sendable, Equatable { public var email: String?; public var plan: String? }
public protocol AccountUsageProvider: Sendable {
    var service: AccountService { get }
    func discover(configDirectory: String?) async -> DiscoveredLogin?
    func fetchUsage(for account: ConnectedAccount, now: Date) async -> AccountUsage
}
public struct UsageDashboard: Codable, Sendable, Equatable {
    public var accounts: [AccountUsage]       // sorted: lowestPercentLeft ascending, nil last, then displayName
    public var updatedAt: Date
    public var lowestPercentLeft: Double?
    public var severity: LimitSeverity
    public static let empty: UsageDashboard
}
public protocol HTTPClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}
extension URLSession: HTTPClient     // 20 s timeout set by callers on the request

@MainActor @Observable public final class AccountStore {
    public private(set) var accounts: [ConnectedAccount]
    public init(userDefaults: UserDefaults = .standard, storageKey: String = "tokamak.accounts.v1")
    @discardableResult public func add(_ account: ConnectedAccount) -> Bool   // false if same service + same resolved folder
    public func remove(id: UUID)
    public func rename(id: UUID, label: String?)
    public var hasRunFirstLaunchDiscovery: Bool  // persisted under "tokamak.accounts.discovered.v1"
}

// UsageStore (rewired), still @MainActor @Observable
public init(providers: [any AccountUsageProvider], accounts: [ConnectedAccount],
            cache: UsageCache? = UsageCache(), refreshIntervalSeconds: TimeInterval = 60)
public private(set) var dashboard: UsageDashboard
public func updateAccounts(_ accounts: [ConnectedAccount])
public var onDashboardUpdated: ((UsageDashboard) -> Void)?
// keeps: start(), stop(), refresh(now:), isRefreshing, refreshIntervalSeconds, showPercentInMenuBar
```

- [ ] **Step 1: Write failing tests** in `AccountStoreTests.swift`:
  - `addsAndPersists`: add a Claude account in an isolated `UserDefaults(suiteName:)`; a new `AccountStore` on the same suite has `accounts.count == 1`.
  - `refusesDuplicateLogin`: add Claude with `configDirectory: nil`, then Claude with `configDirectory: "~/.claude"` → second `add` returns `false`.
  - `allowsSecondFolder`: Claude nil + Claude `"/tmp/claude-work"` → both added.
  - `dashboardSortsByLowestLeft`: `UsageDashboard(accounts:[a(used 10), b(used 95), c(no windows)])` orders b, a, c; `lowestPercentLeft == 5`; `severity == .critical`.
- [ ] **Step 2:** Run `swift test --filter AccountStoreTests` → FAIL (types missing).
- [ ] **Step 3:** Implement `AccountModels.swift`, `AccountStore.swift`, `HTTPClient.swift`. Resolve folders for duplicate checks with `expandingTildeInPath` + `standardizedFileURL`; `nil` resolves to `defaultConfigDirectory`.
- [ ] **Step 4:** Rewrite `UsageStoreTests.swift` against fake providers: `fetchesAllAccountsInParallel` (peak concurrency ≥ 2 with 3 accounts), `oneSlowFailingProviderDoesNotBlockOthers` (dashboard has all 3, the failing one `.unavailable`), `skipsRateLimitedAccountFor300s` (provider returning `.unavailable("Rate limited, retrying in 5 min")` is not called again on a refresh 60 s later, is called at 301 s; the stale entry is kept in the dashboard), `accountWithNoProviderIsUnavailable`.
- [ ] **Step 5:** Rewire `UsageStore`: map each account to the provider whose `service` matches; run `fetchUsage` in a task group; keep coalescing/polling from the current file; drop `DirectoryWatcher` usage and `selectedRange`. `UsageCache` stores `UsageDashboard`.
- [ ] **Step 6:** Set `Package.swift` to `.macOS(.v26)`. Leave the app target compiling by making `TokamakApp` build an empty `UsageStore(providers: [], accounts: [])` and a placeholder label (Task 7 wires it properly). Old views that no longer compile may be deleted now (`AgentCard`, `SparklineView`, `PopoverView` body replaced by `Text("Tokamak")`): Task 6 replaces them.
- [ ] **Step 7:** Run `swift build 2>&1 | grep -E "warning:|error:"` → empty; `swift test` → all pass.
- [ ] **Step 8:** Commit `feat: account models, account store, and account-based usage store`.

---

### Task 2: Claude provider (worktree `w-claude`)

**Files:** Create `Sources/TokamakCore/Accounts/Providers/ClaudeUsageProvider.swift`, `Sources/TokamakCore/Accounts/Providers/KeychainReader.swift`; Test `Tests/TokamakTests/ClaudeUsageProviderTests.swift`.

**Interfaces:**
- Consumes: Task 1 types.
- Produces: `public struct ClaudeUsageProvider: AccountUsageProvider { public init(http: HTTPClient = URLSession.shared, readKeychain: @Sendable @escaping (String) -> Data? = KeychainReader.genericPassword, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) }`; `public enum KeychainReader { public static func genericPassword(service: String) -> Data? }`.

- [ ] **Step 1: Confirm live shapes (no token values printed).** Read Keychain `Claude Code-credentials` with `security find-generic-password -s "Claude Code-credentials" -w` inside a Python `-I` script; GET `https://api.anthropic.com/api/oauth/usage` with `Authorization: Bearer`, `anthropic-beta: oauth-2025-04-20`; print status and the response's key tree with types only. Also find the Keychain service name Claude Code uses for a non-default `CLAUDE_CONFIG_DIR` (inspect `security dump-keychain | grep "Claude Code-credentials"` after running `CLAUDE_CONFIG_DIR=/tmp/cc-probe claude --version`, or read Claude Code's bundled JS for `-credentials`). Record both findings as a comment at the top of the provider. If shapes differ from below, adjust fixtures to the real shape.
- [ ] **Step 2: Failing tests** (fixtures inline):
  - Keychain `{"claudeAiOauth":{"accessToken":"t","expiresAt":<now+1h ms>,"subscriptionType":"max"}}`, `.claude.json` `{"oauthAccount":{"emailAddress":"me@x.com"}}`, response `{"five_hour":{"utilization":88.0,"resets_at":"2026-12-13T22:00:00+00:00"},"seven_day":{"utilization":42.0,"resets_at":"2026-12-18T00:00:00+00:00"},"seven_day_opus":null}` → `status == .ok`, `email == "me@x.com"`, `plan == "Max"`, windows `[("five_hour","5-hour",88,300), ("seven_day","Weekly",42,10080)]`; request had header `anthropic-beta: oauth-2025-04-20`.
  - `seven_day_opus` / `seven_day_sonnet` present → labels `Weekly (Opus)` / `Weekly (Sonnet)`, windowMinutes 10080.
  - Keychain returns nil → `.signInAgain(hint: "Run claude to sign in again")`, no HTTP call made.
  - `expiresAt` in the past → `.signInAgain`, no HTTP call.
  - HTTP 401 → `.signInAgain`; 429 → `.unavailable("Rate limited, retrying in 5 min")`; 200 with HTML body → `.unavailable("Unexpected response")`.
  - `discover(nil)` with valid keychain + `.claude.json` → `DiscoveredLogin(email: "me@x.com", plan: "Max")`; with nil keychain → nil.
  - Custom folder `"/tmp/cc-work"` reads `.claude.json` from that folder and asks the Keychain for the service name found in Step 1.
- [ ] **Step 3:** Run `swift test --filter ClaudeUsageProviderTests` → FAIL.
- [ ] **Step 4:** Implement. Default folder `~/.claude` but email file is `~/.claude.json` (home) for the default and `<folder>/.claude.json` otherwise. Plan = capitalized `subscriptionType`. Request timeout 20 s. `KeychainReader` uses `SecItemCopyMatching` (`kSecClassGenericPassword`, `kSecAttrService`, `kSecReturnData`).
- [ ] **Step 5:** Run tests → PASS; `swift build` has no warnings.
- [ ] **Step 6:** Commit `feat: Claude usage-left provider`.

---

### Task 3: Codex provider (worktree `w-codex`)

**Files:** Create `Sources/TokamakCore/Accounts/Providers/CodexUsageProvider.swift`; Test `Tests/TokamakTests/CodexUsageProviderTests.swift`.

**Interfaces:**
- Consumes: Task 1 types; existing `CodexSource(rootDirectory:)` and its `AgentUsage.rateLimits` for fallback.
- Produces: `public struct CodexUsageProvider: AccountUsageProvider { public init(http: HTTPClient = URLSession.shared, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) }`.

- [ ] **Step 1: Confirm live shape** (key tree only): GET `https://chatgpt.com/backend-api/wham/usage` with `Authorization: Bearer <tokens.access_token>`, `ChatGPT-Account-Id: <tokens.account_id>` from `~/.codex/auth.json`. Email: decode the JWT payload of `tokens.id_token` (base64url, no verification) for `email`. Adjust fixtures to the real shape.
- [ ] **Step 2: Failing tests:**
  - auth.json fixture + response `{"plan_type":"plus","rate_limit":{"primary_window":{"used_percent":26,"limit_window_seconds":18000,"reset_at":1797220000},"secondary_window":{"used_percent":76,"limit_window_seconds":604800,"reset_at":1797600000}}}` → `.ok`, `plan == "Plus"`, windows `[("primary","5-hour",26,300,reset 1797220000), ("secondary","Weekly",76,10080,…)]`, headers present.
  - Label from `limit_window_seconds`: 18000 → `5-hour`, 604800 → `Weekly`, other → `"\(minutes/60)-hour"`.
  - No auth.json or no `access_token` → `.signInAgain(hint: "Run codex login")`.
  - HTTP 401 → `.signInAgain`; network error with a logs folder containing a `token_count` rollout fixture (reuse `Tests/TokamakTests/Fixtures` Codex fixture) → `.ok` with windows from logs; network error with no logs → `.unavailable("Couldn't reach Codex")`.
  - Custom folder uses `<folder>/auth.json` and `<folder>/sessions` for fallback.
  - `discover` returns email from `id_token` and plan nil when no network is needed.
- [ ] **Step 3:** `swift test --filter CodexUsageProviderTests` → FAIL.
- [ ] **Step 4:** Implement.
- [ ] **Step 5:** Tests PASS, no warnings.
- [ ] **Step 6:** Commit `feat: Codex usage-left provider with log fallback`.

---

### Task 4: Gemini provider (worktree `w-gemini`)

**Files:** Create `Sources/TokamakCore/Accounts/Providers/GeminiUsageProvider.swift`; Test `Tests/TokamakTests/GeminiUsageProviderTests.swift`.

**Interfaces:**
- Consumes: Task 1 types.
- Produces: `public struct GeminiUsageProvider: AccountUsageProvider { public init(http: HTTPClient = URLSession.shared, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) }`.

- [ ] **Step 1: Confirm live shape** (key tree only) with `~/.gemini/oauth_creds.json` `access_token`: `POST https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` body `{"metadata":{"ideType":"IDE_UNSPECIFIED","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}`, then `POST …/v1internal:retrieveUserQuota` body `{"project":"<cloudaicompanionProject>"}`. If `retrieveUserQuota` doesn't exist or returns no buckets, stop and report back. The provider then returns `.unavailable("Gemini doesn't report limits for this account")`, and that is acceptable.
- [ ] **Step 2: Failing tests:**
  - creds `{"access_token":"t","expiry_date":<now+1h ms>}`, `google_accounts.json` `{"active":"me@gmail.com"}`, loadCodeAssist `{"cloudaicompanionProject":"proj-1","currentTier":{"id":"free-tier","name":"Gemini Code Assist for individuals"}}`, quota `{"buckets":[{"modelId":"gemini-2.5-pro","tokenType":"REQUESTS","remainingFraction":0.9,"resetTime":"2026-12-14T08:00:00Z"},{"modelId":"gemini-2.5-flash","tokenType":"REQUESTS","remainingFraction":0.5,"resetTime":"2026-12-14T08:00:00Z"}]}` → `.ok`, `email == "me@gmail.com"`, `plan == "Free"`, windows `[("gemini-2.5-pro","Daily · 2.5 Pro",10,1440), ("gemini-2.5-flash","Daily · 2.5 Flash",50,1440)]`; quota request body has `"project":"proj-1"`.
  - `expiry_date` past or missing creds → `.signInAgain(hint: "Run gemini to sign in again")`, no HTTP.
  - 401 → `.signInAgain`; 429 → rate-limited status; empty `buckets` → `.unavailable("Gemini doesn't report limits for this account")`.
- [ ] **Step 3:** `swift test --filter GeminiUsageProviderTests` → FAIL.
- [ ] **Step 4:** Implement. Plan from `currentTier.id`: `free-tier` → `Free`, `standard-tier` → `Standard`, else `currentTier.name`. Model label: strip `gemini-`, title-case words (`2.5-pro` → `2.5 Pro`).
- [ ] **Step 5:** Tests PASS, no warnings.
- [ ] **Step 6:** Commit `feat: Gemini usage-left provider`.

---

### Task 5: Grok provider (worktree `w-grok`)

**Files:** Create `Sources/TokamakCore/Accounts/Providers/GrokUsageProvider.swift`; Test `Tests/TokamakTests/GrokUsageProviderTests.swift`.

**Interfaces:**
- Consumes: Task 1 types.
- Produces: `public struct GrokUsageProvider: AccountUsageProvider { public init(runCommand: @Sendable @escaping (URL, [String], TimeInterval) async throws -> (status: Int32, stdout: Data) = GrokUsageProvider.runProcess, candidateBinaries: [URL] = GrokUsageProvider.defaultBinaries, fileExists: @Sendable (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path) }) }`; `defaultBinaries` = `~/.grok/bin/grok`, `~/.local/bin/grok`, `/opt/homebrew/bin/grok`, `/usr/local/bin/grok`.

- [ ] **Step 1: Failing tests:**
  - stdout `{"status":"ok","plan":"Plus","period":"weekly","usedPercent":100.0,"resetsAt":"2026-12-17T20:28:02Z","payAsYouGo":{"mode":"limited","usedCents":0,"limitCents":100},"partialFailure":null}` → `.ok`, `plan == "Plus"`, windows `[("weekly","Weekly",100,10080, reset 2026-12-17T20:28:02Z)]`; invoked args `["usage","--json"]`.
  - `period: "monthly"` → label `Monthly`, 43200.
  - `status: "managedByTeam"` → `.unavailable("Usage limits are managed by your team")`; any other non-ok status → `.unavailable(status)`.
  - No candidate binary exists → `.unavailable("Grok CLI not found")`, runner not called.
  - Runner throws timeout → `.unavailable("Grok didn't respond")`; non-zero exit → `.unavailable("Grok usage failed")`; non-JSON stdout → `.unavailable("Unexpected response")`.
  - First existing candidate wins (2nd exists, 1st doesn't → 2nd used).
  - `discover(nil)` → `DiscoveredLogin(email: nil, plan: "Plus")` when ok; nil when not found.
- [ ] **Step 2:** `swift test --filter GrokUsageProviderTests` → FAIL.
- [ ] **Step 3:** Implement `runProcess` with `Process`, stdout pipe, `terminate()` after the timeout (15 s from the provider), environment inherits plus `HOME`.
- [ ] **Step 4:** Tests PASS, no warnings.
- [ ] **Step 5:** Commit `feat: Grok usage-left provider via grok usage --json`.

---

### Task 6: Liquid Glass popover, Accounts settings, logos (worktree `w-ui`)

**Files:**
- Create: `Sources/Tokamak/Resources/Logos/{claude,openai,gemini,grok}.png` (copy from `.superpowers/brainstorm/87255-1797214463/content/`; convert `gemini.svg` to a 128 px PNG with `rsvg-convert` or `qlmanage -t -s 128`, fall back to `sips`) and add `resources: [.process("Resources")]` to the `Tokamak` executable target.
- Create: `Sources/Tokamak/Views/ServiceLogo.swift`, `AccountCard.swift`, `PopoverView.swift` (replace), `MenuBarLabelView.swift` (replace), `Settings/SettingsRootView.swift`, `Settings/AccountsPane.swift`, `Settings/AddAccountSheet.swift`, `Settings/GeneralPane.swift`, `Settings/AlertsPane.swift`
- Create: `Sources/TokamakCore/Accounts/ResetFormatter.swift`
- Delete: `Sources/Tokamak/Views/AgentCard.swift`, `SparklineView.swift`, `SettingsView.swift` (if Task 1 didn't already)
- Test: `Tests/TokamakTests/ResetFormatterTests.swift`

**Interfaces:**
- Consumes: Task 1 (`UsageDashboard`, `AccountUsage`, `AccountStore`, `AccountService`, `AccountUsageProvider.discover`, `UsageStore.dashboard`, `UsageStore.isRefreshing`), existing `TokamakSettings` (refresh interval, showPercentInMenuBar, notificationsEnabled, launchAtLogin).
- Produces: `PopoverView(store: UsageStore, onConnectAccount: () -> Void)`, `MenuBarLabelView(dashboard: UsageDashboard, showPercent: Bool)`, `SettingsRootView(settings: TokamakSettings, accounts: AccountStore, providers: [any AccountUsageProvider])`, `public enum ResetFormatter { public static func text(resetsAt: Date?, now: Date, calendar: Calendar) -> String? }`.

- [ ] **Step 1: Failing tests** for `ResetFormatter` (UTC calendar, now = 2026-12-13 18:00):
  - +80 min → `"1h 20m"`; +45 min → `"45m"`; +30 h on 2026-12-15 → `"Tue"`; +9 days → `"Dec 22"`; past date → `nil`; nil → `nil`.
- [ ] **Step 2:** `swift test --filter ResetFormatterTests` → FAIL; implement; → PASS.
- [ ] **Step 3: Popover** per spec §Popover and mockup `popover-a-logos.html`: `GlassEffectContainer` with a `.glassEffect(.regular, in: .rect(cornerRadius: 16))` card per account; row = window label, `ProgressView(value: percentLeft, total: 100)` tinted green / `.orange` (≤20 left) / `.red` (≤5 left), text `"\(Int(left))% left"` + `" · \(reset)"` when `ResetFormatter` returns a value. Non-ok status shows its message (and hint) instead of rows. Empty dashboard → "Connect your first account" card. Footer: `+ Connect account` (calls `onConnectAccount`), Settings (`openSettings`), Quit (⌘Q). Width 340.
- [ ] **Step 4: Menu bar label:** shows `"\(Int(lowestPercentLeft))%"` when `showPercent`; tint by `dashboard.severity`. Accessibility label `"Tokamak, lowest 12 percent left"`.
- [ ] **Step 5: Settings** per spec §Settings and mockup `connect-accounts.html`: `NavigationSplitView` sidebar Accounts / General / Alerts. Accounts: grouped `List` rows (logo, `Service · label-or-email`, email · plan · non-default folder, status dot from the latest dashboard if provided, else none), `+ Add Account…`, `Remove`, double-click → rename text field. Add sheet: service picker (4 services) → `discover(configDirectory:)` → "Found <Service> login: <email> (<plan>)" or the not-found copy `No <Service> login found. Run <cli> and sign in, then try again.`; "Choose another config folder…" (`NSOpenPanel`, directories only, hidden when `!supportsCustomFolder`); Connect disabled until found; duplicate → inline "This account is already connected."
- [ ] **Step 6:** Add `#Preview`s with a fake dashboard (2 Claude, Codex, Gemini, Grok team-managed) in light and dark (`.preferredColorScheme`). `swift build` with no warnings.
- [ ] **Step 7:** Commit `feat: Liquid Glass popover and Accounts settings`.

---

### Task 7: Integration (main session, after merging 2–6)

**Files:** Modify `Sources/Tokamak/TokamakApp.swift`, `Sources/TokamakCore/Store/ThresholdNotifier.swift`, `Sources/TokamakCore/Store/TokamakSettings.swift`, `Tests/TokamakTests/SettingsTests.swift`; Create `Sources/TokamakCore/Accounts/FirstLaunchDiscovery.swift`; Test `Tests/TokamakTests/FirstLaunchDiscoveryTests.swift`.

**Interfaces:** Consumes everything above. Produces `public func runFirstLaunchDiscovery(store: AccountStore, providers: [any AccountUsageProvider]) async`.

- [ ] **Step 1: Failing tests:** `ThresholdNotifier.evaluate(_ dashboard: UsageDashboard, enabled:)` keyed by account id: fires once at 80% used, escalates at 95%, resets below 80%; alert title `"Claude · Work: 12% left"`. `runFirstLaunchDiscovery`: adds one account per provider whose `discover(nil)` is non-nil, sets `hasRunFirstLaunchDiscovery`, does nothing on a second call.
- [ ] **Step 2:** Run → FAIL; implement; run → PASS.
- [ ] **Step 3:** Remove `enabledAgents`, `customLogPaths`, `claudeFiveHourBudget` from `TokamakPreferences` (decoder already ignores unknown keys); update `SettingsTests`.
- [ ] **Step 4:** Wire `TokamakApp`: providers `[ClaudeUsageProvider(), CodexUsageProvider(), GeminiUsageProvider(), GrokUsageProvider()]`; `AccountStore`; `UsageStore(providers:accounts:)`; `.onChange(of: accountStore.accounts)` → `store.updateAccounts`; settings → refresh interval / showPercent; `onDashboardUpdated` → notifier; first-launch discovery in a `Task` at init; Settings scene `SettingsRootView`; popover `onConnectAccount` opens Settings.
- [ ] **Step 5:** `swift build` no warnings; `swift test` all pass.
- [ ] **Step 6: Manual check:** `bash scripts/build-app.sh && open build/Tokamak.app`; allow Keychain "Always Allow"; compare each card with `claude` `/usage`, `codex` `/status`, `grok usage --json`; toggle System Settings → Appearance light/dark and confirm popover + Settings follow; quit the app afterwards.
- [ ] **Step 7:** Commit `feat: wire accounts dashboard into the app`, push, open PR closing the spec.
