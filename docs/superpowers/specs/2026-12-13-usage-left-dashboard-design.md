# Usage-left dashboard across connected accounts

Date: 2026-12-13 · Status: draft, awaiting approval · Replaces PRD §Limits, F8, F12

## Why

Running several coding agents at once means checking `/usage` in each one, one by one. Tokamak becomes a single menu bar dashboard: click once, see how much is **left** on every subscription you are signed into, and when each limit resets.

The PRD got this wrong. It counted tokens from logs and compared Claude against a budget the user typed in. That number is a guess. The user wants the real numbers each service shows in its own `/usage`.

## Goals

- The popover lists every connected account. Each account shows each of its limits as **% left** with reset time (layout "A", see mockups).
- Several accounts per service (e.g. Claude Work + Claude Personal).
- Settings is built around **Accounts**: add, see status, remove. Like System Settings → Internet Accounts.
- Liquid Glass look; follows the system light/dark setting automatically.
- Official service logos (Claude, OpenAI for Codex, Gemini, Grok).

## Non-goals

- OpenCode (left out for now; it runs on other providers' subscriptions).
- Dollar cost estimates or pricing tables (dropped for the MVP).
- Signing in inside Tokamak. It reuses the login each CLI already saved.
- API-key (pay-per-token) usage. Subscriptions only.

## Anti-goals (would be a failure even if it works)

- Logging the user out of a CLI. Tokamak must never refresh or rotate a CLI's OAuth tokens; it only reads them.
- Sending a token anywhere except that token's own service.
- A blank or crashed popover when one service fails. A failing account shows its own error row; the rest still render.

## Approaches considered

1. **Reuse each CLI's existing login (picked).** Read the token the CLI saved; call the same usage endpoint its `/usage` uses (or the CLI's own JSON command). Real numbers, no passwords, works for extra accounts via their config folders. Needs the CLI to be signed in.
2. Sign in inside Tokamak with each provider's OAuth. Most polished, but these services offer no third-party sign-in; it would mean copying the CLIs' private client IDs, which can be blocked at any time.
3. Logs only, no network. Keeps the PRD's privacy rule, but only Codex logs limits, so Claude/Gemini/Grok would show nothing.

The user confirmed network access is fine.

## Data sources (one per service)

| Service | Login read from | Usage call | Limits shown |
|---|---|---|---|
| Claude | none read by Tokamak (no Keychain access). `claude auth status --json` → `loggedIn`, `email`, `subscriptionType` (plan), 15 s timeout. A non-default config folder is passed as `CLAUDE_CONFIG_DIR` | run `claude -p /usage --output-format json --no-session-persistence` from the temp directory, 30 s timeout → `{is_error, result}`; `result` is the `/usage` text. `--no-session-persistence` keeps each poll from saving a session. Binary looked up at `/opt/homebrew/bin/claude`, `~/.local/bin/claude`, `~/.claude/local/claude`, `/usr/local/bin/claude` | parsed line by line: `Current session: N% used … resets <when> (<TZ>)` → 5-hour; `Current week (all models)` → Weekly; `Current week (<Model>)` → `Weekly (<Model>)`. Reset text has no year: take the current one, or next year if that is over a day in the past |
| Codex | `<CODEX_HOME or ~/.codex>/auth.json` → `tokens.access_token`, `tokens.account_id` | `GET https://chatgpt.com/backend-api/wham/usage`, headers `Authorization: Bearer …`, `ChatGPT-Account-Id: …` | primary (5-hour) and secondary (weekly) windows: `used_percent`, reset time; `plan_type` |
| Gemini | `<~/.gemini>/oauth_creds.json` (`access_token`, `expiry_date`); email from `google_accounts.json` → `active` | Code Assist: `POST https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist` (for project + tier), then `…:retrieveUserQuota` | per-model daily buckets (`remainingFraction`, `resetTime`); show the tightest one, list others in the card |
| Grok | none read by Tokamak | run `grok usage --json` (verified 2026-12-13) → `{status, plan, period, usedPercent, resetsAt}`. Binary looked up at `~/.grok/bin/grok`, then `~/.local/bin/grok`, then `/opt/homebrew/bin/grok` (a menu bar app doesn't inherit the shell `PATH`). 15 s timeout | one window: weekly/monthly. *Call:* one Grok account only, since the command reports whichever account the CLI is signed into; the folder picker is hidden for Grok |

Codex keeps its existing log parser as a fallback when the network call fails (logs already carry `rate_limits`).

Endpoint shapes for Codex and Gemini are from the CLIs' own behaviour and must be confirmed against a live response in the first build step. Each client decodes leniently (unknown fields ignored, missing windows skipped) and turns any non-2xx into an account status, never a crash.

## Token rules

- Read-only. If a token is expired (`expiresAt`/`expiry_date` in the past, or a 401), mark the account **"Sign in again"** with a hint (`run claude` / `codex login` / `gemini`) and do not refresh it. The CLI refreshes its own token next time it runs; Tokamak picks it up on the next poll.
- Tokens are re-read from disk on each poll, never cached to Tokamak's own storage.
- Claude: Tokamak never reads the Claude Code token. It runs the `claude` CLI (`auth status --json`, then `-p /usage --output-format json --no-session-persistence`), which uses and refreshes its own Keychain login, so there is no Keychain prompt. `is_error`, a non-zero exit, or "not logged in" / `/login` text → **"Sign in again"**; no response in 30 s → "Claude didn't respond".

## Accounts model

```
ConnectedAccount (Codable, persisted in UserDefaults)
  id: UUID
  service: claude | codex | gemini | grok
  configDirectory: String?   // nil = the CLI's default (~/.claude, ~/.codex, ~/.gemini)
  label: String?             // user nickname, e.g. "Work"; default = email
```

Email and plan are not stored. They come from the live read each poll.

```
AccountUsage
  account: ConnectedAccount
  email, plan: String?
  windows: [RateLimitWindow]          // existing model: usedPercent, resetsAt, label
  status: ok | signInAgain | unavailable(String) | loading
  fetchedAt: Date
```

Each service implements one protocol:

```
protocol AccountUsageProvider: Sendable {
  func discover(configDirectory: String?) async -> DiscoveredLogin?  // for Add Account: email + plan, or nil
  func fetchUsage(for account: ConnectedAccount) async -> AccountUsage
}
```

`UsageStore` keeps its polling, coalescing and cache, but its unit of work becomes `[ConnectedAccount]` → `[AccountUsage]`, fetched in parallel. Default poll: 60 s, with a 5-minute backoff per account after a 429. The menu bar label shows the **lowest % left** across accounts, tinted amber below 20% left and red below 5% left (same thresholds as before, inverted to "left").

Threshold notifications keep working off the same windows (fire when an account's window drops below 20% / 5% left).

## Popover (layout A)

- Header: "Usage left", updated time.
- One glass card per account: logo, `Service · label`, email, plan pill, then one row per window: name (5-hour / Weekly / Daily), bar of % **left**, `NN% · resets in 1h 20m` (or weekday/date when > 24 h).
- Card sort: by lowest % left first, so whatever is about to run out is on top.
- Account with a status other than ok: the card shows the status line instead of bars ("Sign in again — run `codex login`").
- Footer: "+ Connect account" (opens Settings → Accounts), Settings, Quit.
- No accounts yet: a single glass card "Connect your first account" with the button.

## Settings

Sidebar: **Accounts**, **General** (refresh interval, show % in menu bar, launch at login), **Alerts** (notifications on/off).

Accounts pane: grouped list of accounts (logo, name, email · plan · non-default folder, status dot), `+ Add Account…`, `Remove`. Double-click to rename the label.

Add Account sheet: pick Claude / Codex / Gemini / Grok → Tokamak runs `discover` on the default folder and shows "Found Claude Code login: me@x.com (Pro)". Buttons: Cancel, Connect. Link "Different account? Choose another config folder…" opens a folder picker and re-runs discover. If nothing is found: "No Claude Code login found. Run `claude` and sign in, then try again." Connecting the same service+folder twice is refused.

First launch migration: auto-add one account for each service whose default login is found, so the popover isn't empty on day one.

## Look

*Call:* raise the package's minimum macOS from 15 to 26, since Liquid Glass APIs need it (this Mac runs 27).

- SwiftUI on macOS 26+ APIs: `GlassEffectContainer` + `.glassEffect()` for the popover cards and the Settings sheet; system semantic colors (`.primary`, `.secondary`, system green/orange/red) so light and dark follow System Settings with no custom palette.
- Logos bundled as asset images (from each service's own site icon): Claude sunburst, OpenAI knot (Codex), Gemini sparkle, Grok mark. Shown at 22–26 pt with a rounded rect; OpenAI/Gemini on a white tile in both modes.
- Mockups: `.superpowers/brainstorm/87255-1797214463/content/popover-a-logos.html`, `connect-accounts.html`.

## What goes away

- Claude 5-hour token budget setting and its estimated gauge.
- Agent on/off toggles and custom log-path fields (replaced by Accounts).
- Token-count cards, sparkline and 7-day total in the popover. The log parsers stay in the codebase (Codex uses its as a fallback) but are no longer shown. **Builder's call flagged for Kayne:** delete the unused parsers later if nothing needs them.

## Testing

- Each provider: decode fixtures for an ok response, missing windows, 401, 429, malformed JSON. Grok: fixture JSON plus "command not found" and non-zero exit.
- Account discovery: temp config dirs with/without login files.
- Store: one failing account doesn't block the others; sort by lowest % left.
- Manual: run the packaged app, connect all four on this Mac, compare numbers with each CLI's `/usage` and grok.com/dashboard; toggle light/dark in System Settings.

## Calls made while writing this (check these)

- One Grok account only (see Data sources).
- Minimum macOS raised to 26.
- Notifications fire at 20% / 5% **left** (the old 80% / 95% used).
- First launch auto-adds every default login it finds.
- Log parsers hidden, not deleted.

## Left to the builder

- Exact Codex/Gemini response field names (confirm against live responses in step 1).
- Card spacing, animation, and copy details within the mockups.
