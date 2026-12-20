<p align="center">
  <img src="web/assets/hero.png" alt="Tokamak product preview: five agents, one ring" width="100%">
</p>

# Tokamak

[![Test](https://github.com/kayne-lee/tokamak/actions/workflows/test.yml/badge.svg)](https://github.com/kayne-lee/tokamak/actions/workflows/test.yml)

A native macOS menu bar app that shows how much room you have left in Claude Code, Codex, Antigravity, Grok, and OpenCode — in one ring.

- **One glance.** The menu bar ring shows the lowest limit across every connected account. It tints amber at 80% used and red at 95%.
- **Every window.** 5-hour, weekly, and monthly limits, with reset times.
- **No new account.** Tokamak reuses the login each CLI already saved. No API-key screen, no Tokamak account.
- **Read-only.** It reads usage fields, never prompt content, and never writes to the agent folders.

Landing page: **https://tokamak-eight.vercel.app/**

## Supported agents

| Agent | Source | What Tokamak reads |
|---|---|---|
| Claude Code | `claude -p /usage`, `claude auth status` | 5-hour and weekly windows |
| Codex | `chatgpt.com/backend-api/wham/usage` with `~/.codex/auth.json` | 5-hour and weekly windows |
| Antigravity | `agy usage --json` | Gemini and Claude/GPT quotas |
| Grok | `grok usage --json` | Weekly or monthly quota |
| OpenCode | `opencode.ai/zen/go/v1/usage` with the login in `~/.local/share/opencode/opencode.db` | 5-hour, weekly, monthly |

The OpenCode database and the CLI folders are opened read-only. Tokamak never refreshes or writes the saved logins.

## Install

### Download

[Download Tokamak 0.1.1 for macOS](https://github.com/kayne-lee/tokamak/releases/download/v0.1.1/Tokamak.dmg) — Apple silicon.

The build is ad-hoc signed, not notarized. On first launch macOS may ask you to confirm; right-click the app and choose **Open**. The SHA-256 is in the [release notes](https://github.com/kayne-lee/tokamak/releases/tag/v0.1.1).

### Build from source

Requires **macOS 26** and the **Swift 6.2** toolchain.

```bash
git clone https://github.com/kayne-lee/tokamak.git
cd tokamak
./scripts/build-app.sh
open build/Tokamak.app
```

`build-app.sh` ad-hoc signs the bundle. That is what lets macOS register the app for notifications on your Mac; it is not a substitute for notarization.

After launch, click the ring in the menu bar, open **Settings → Accounts → + Add Account…**, and connect the login each CLI already has.

The first launch discovers accounts that are already signed in. If you add a new CLI later, add it from the same sheet.

## How it works

Each provider is small and isolated:

- `Sources/TokamakCore/Accounts/Providers/` reads one service's usage.
- `Sources/TokamakCore/Store/UsageStore.swift` refreshes accounts in parallel and caches the last snapshot.
- `Sources/Tokamak/Views/` is the menu bar label, popover, and Settings window.

The app is a menu bar extra (`LSUIElement`), so it has no Dock icon. It uses SwiftUI, system materials, and a template menu bar image that adapts to light and dark menu bars.

## Privacy

- No Tokamak account, no analytics, no telemetry.
- Only usage metadata: token counts, limit percentages, plan names, and reset times.
- No prompt or response content is read.
- Disk access to agent folders and `opencode.db` is read-only.
- Tokamak runs each CLI's own usage command, or calls the same usage endpoint that CLI uses. Nothing else goes over the network.

## Settings

- **General:** launch at login, refresh interval.
- **Accounts:** add, remove, and rename accounts; use a different config folder for Claude or Codex.
- **Alerts:** a notification when an account drops to 20% left and again at 5% left.

## Development

```bash
swift test                 # 98 tests
./scripts/build-app.sh     # release build + app bundle + ad-hoc signature
```

The landing page is static:

```bash
python3 -m http.server 4173 -d web
open http://localhost:4173
```

Project layout:

```
Sources/Tokamak/           menu bar app, popover, Settings
Sources/TokamakCore/       providers, models, store, cache, notifications
Tests/TokamakTests/        parser and provider tests with fixtures
web/                       static landing page (no build step)
scripts/build-app.sh       package and sign the app
Packaging/                 Info.plist and app icon
PRD.md                     original product notes
```

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). For security-sensitive reports, use [SECURITY.md](SECURITY.md), not a public issue.

## License

MIT © 2026 Kayne Lee. See [LICENSE](LICENSE).

Tokamak is not affiliated with Anthropic, OpenAI, Google, xAI, or OpenCode. Claude, Codex, Antigravity, Grok, and OpenCode are trademarks of their owners.
