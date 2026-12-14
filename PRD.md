# Tokamak — PRD

> A tokamak contains a fusion reaction. Tokamak contains your token burn.

**One line:** A native macOS menu bar app that shows how much you've used each AI coding agent (Claude Code, Codex, Antigravity, Grok, OpenCode), and how close you are to its rate limits, with one click.

**Status:** Draft v1 · 2026-12-13 · Owner: Kayne

---

## 1. Problem

You run several AI agents a day. Each one keeps its usage in a different place: a `/usage` command, a web dashboard, log files. You only find out you've hit a limit when the agent stops working. There's no single glanceable place to check.

## 2. Goals

1. **One click, one glance.** Click the menu bar icon and see every agent's usage today and how close each is to its limits.
2. **Feels like Apple made it.** Native SwiftUI, system materials, SF Symbols, SF Pro. Same polish bar as Raycast or Superwhisper.
3. **Zero setup for v1.** It reads the log files the agents already write on disk. No API keys, no logins, no network.
4. **Invisible when idle.** No Dock icon, close to 0% CPU, under 50 MB RAM.

### Non-goals (v1)
- Cost billing or invoices (estimated $ is fine; exact billing isn't)
- Cloud sync, accounts, teams
- Windows or Linux
- Web dashboards that need scraping or session cookies (Cursor, ChatGPT web, Claude.ai web)
- Charts beyond a simple 7-day sparkline

## 3. Users

Just you to start: a developer running Claude Code, Codex and Gemini CLI on one Mac. If it turns out good, it ships as an open-source GitHub release.

## 4. Data sources (verified on this machine)

| Agent | Where it logs | What we can get |
|---|---|---|
| **Claude Code** | `~/.claude/projects/**/*.jsonl` | Per message: `message.model`, `message.usage` (`input_tokens`, `output_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`), `timestamp`. Group by project folder. |
| **Codex CLI** | `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` | `event_msg` → `token_count` events, including **`rate_limits.primary/secondary.used_percent`**, `window_minutes` and `resets_at`. This gives real limit gauges. |
| **Gemini CLI** | `~/.gemini/tmp/<hash>/chats/*` | Session chats. Token fields still need checking (open question). |
| **OpenCode** | `~/.local/share/opencode/opencode.db` | OAuth login in `credential`; `GET https://opencode.ai/zen/go/v1/usage` gives rolling, weekly and monthly `percent` + `resetsAt`. Read-only. |

**Rule:** read-only. Tokamak never writes to these folders.

**Limits for Claude Code:** the logs don't include rate-limit %. v1 shows a *rolling 5-hour token total* against a limit you set yourself in Settings. A v2 option is the OAuth usage endpoint that Claude Code's `/usage` uses. That would mean reading a token from Keychain, so it's deferred and has to be opt-in.

## 5. UX

### 5.1 Menu bar icon
- A monochrome SF Symbol-style template image (a ring or torus glyph) that adapts to light and dark menu bars.
- No text next to it. The ring alone shows the highest limit; the tint carries severity.
- Tints amber at ≥ 80% and red at ≥ 95% of any limit. This is the only color in the menu bar.

### 5.2 Popover (click the icon)
`MenuBarExtra` with `.menuBarExtraStyle(.window)`, about 340 pt wide, standard system material background (Liquid Glass on macOS 26+).

```
┌──────────────────────────────────────┐
│ Tokamak                Today ▾   ⚙︎   │  ← range: Today / 7d / 30d
├──────────────────────────────────────┤
│ ◉ Claude Code             1.2M tok   │
│   5h window   ████████░░░░  64%      │
│   ~$4.10 est · opus-5-5 · 3 sessions │
│                                      │
│ ◉ Codex                   310K tok   │
│   5h  ███░░░░░░░  28%  resets 2:14pm │
│   wk  █░░░░░░░░░   9%  resets Thu    │
│                                      │
│ ◉ Gemini CLI              —          │
│   No activity today                  │
├──────────────────────────────────────┤
│ ▁▂▅▃▇▂▄  last 7 days        Updated 3s│
└──────────────────────────────────────┘
```

- Each agent row expands (disclosure) to show its top projects and models.
- Agents that aren't installed are hidden. Installed but idle agents show "No activity".
- Keyboard: `⌘,` opens Settings, `⌘R` refreshes, `Esc` closes, arrow keys move between rows.
- Tokens shown with compact formatting (`1.2M`). Monospaced digits so numbers don't jiggle.

### 5.3 Settings window (SwiftUI `Settings` scene, tabbed like System Settings)
- **General:** Launch at login (`SMAppService`), refresh interval
- **Agents:** turn each one on or off, set a custom log path, set your Claude 5h token limit
- **About:** version, GitHub link

### 5.4 Design rules
- System font, system colors, `.secondary` labels, 8 pt grid
- Progress bars: rounded capsules with semantic tint (accent, then orange, then red)
- Motion: default SwiftUI springs only, and respect Reduce Motion
- Full VoiceOver labels ("Codex, 28 percent of 5-hour limit, resets at 2:14 PM")
- Must look right in Light, Dark, and Increase Contrast

## 6. Functional requirements

| ID | Requirement | Priority |
|---|---|---|
| F1 | App runs only in the menu bar (`LSUIElement = YES`, no Dock icon) | P0 |
| F2 | Parse Claude Code JSONL into tokens per day, model and project | P0 |
| F3 | Parse Codex JSONL into tokens plus the latest `rate_limits` snapshot | P0 |
| F4 | Popover with a per-agent card, Today/7d/30d range | P0 |
| F5 | Watch log dirs with FSEvents (`DispatchSource` / `FSEventStream`), refresh live; fall back to a 60 s timer | P0 |
| F6 | Incremental parsing: remember the byte offset per file so lines aren't re-read | P1 |
| F7 | Threshold alerts: menu bar tint at 80% and 95%, plus an optional `UserNotifications` banner | P1 |
| F8 | Estimated $ per agent from a bundled price table (JSON, easy to edit) | P1 |
| F9 | Launch at login | P1 |
| F10 | Gemini CLI parser | P2 |
| F11 | 7-day sparkline (Swift Charts) | P2 |
| F12 | Opt-in Claude OAuth usage endpoint for real limit % | P3 |

## 7. Technical design

- **Stack:** Swift 6, SwiftUI, Swift Charts. **No third-party dependencies.**
- **Target:** macOS 15+ (use Liquid Glass APIs when available on 26+).
- **Shape:**
  ```
  Tokamak/
    TokamakApp.swift        // MenuBarExtra + Settings scenes
    Model/UsageSnapshot.swift
    Sources/ClaudeCodeSource.swift   // protocol UsageSource { func load(since:) async -> AgentUsage }
    Sources/CodexSource.swift
    Sources/GeminiSource.swift
    Store/UsageStore.swift  // @Observable, owns sources + file watcher
    Views/PopoverView.swift, AgentCard.swift, SettingsView.swift
  TokamakTests/             // parser tests against fixture .jsonl files
  ```
- **Parsing:** stream line by line (`FileHandle.bytes.lines`) and decode only the fields we need. Skip and count malformed lines, never crash. Only scan files whose modified date falls in the selected range.
- **State:** in memory, plus a small JSON cache of daily totals in `~/Library/Application Support/Tokamak/` for fast launches.
- **Sandbox:** the app needs to read `~/.claude`, `~/.codex` and `~/.gemini`. Ship it **unsandboxed** with Developer ID and notarization, distributed outside the App Store. (An App Store build would need a user-granted folder bookmark; skip that for now.)
- **Privacy:** never reads message *content*, only usage fields. No network in v1.

## 8. Milestones

| # | Milestone | Done when |
|---|---|---|
| M0 | **Skeleton** (half a day) | Xcode project, `MenuBarExtra` shows "Hello", no Dock icon |
| M1 | **Claude Code** (1 day) | Popover shows real Claude Code tokens for today. Parser tests pass on fixtures. |
| M2 | **Codex + limits** (1 day) | Codex card with live 5h and weekly gauges plus reset times |
| M3 | **Live + polish** (1–2 days) | FSEvents refresh, range picker, expanding rows, menu bar % and tint, Settings, launch at login |
| M4 | **Ship** (half a day) | App icon, notarized DMG, README with screenshots, GitHub release |
| M5 | **Extras** | Gemini, sparkline, notifications, $ estimates |

## 9. Success metrics
- Popover opens in under 100 ms. Idle CPU near 0%. RAM under 50 MB.
- Totals match `npx ccusage daily` within 1% for Claude Code.
- You stop running `/usage` by hand.

## 10. Risks & open questions
- **Log formats aren't public APIs.** Any agent update could change them. Keep each parser small and isolated, back it with fixture tests, and fail soft ("format changed" badge, not a crash).
- **Claude limit %** isn't in the logs. Is a user-set budget good enough for v1? (Assumed yes.)
- **Gemini token fields:** need to inspect `~/.gemini/tmp/*/chats` before committing to F10.
- **Prior art:** `ccusage` (CLI) and some open-source menu bar trackers already exist. Look at them for parsing edge cases (deduping streamed messages by `message.id` / `requestId`). Tokamak's edge is the native UI and covering several agents.
- **Name check:** confirm "Tokamak" isn't already taken on GitHub or the App Store before the icon gets designed.
