<p align="center">
  <img src="web/assets/hero.png" alt="Ora menu bar popover showing usage left for each AI agent" width="100%">
</p>

# Ora

[![Test](https://github.com/kayne-lee/ora/actions/workflows/test.yml/badge.svg)](https://github.com/kayne-lee/ora/actions/workflows/test.yml)

A native macOS menu bar app that shows how much is left of your Claude Code, Codex, Antigravity, Grok, and OpenCode limits in one ring.

The ring counts each service's account with the most left, so draining one of several logins in turn keeps it calm. It turns amber when a service is down to 20% left and red at 5%. Click it to see each account's 5-hour, weekly, and monthly windows. Hover a row for its reset time; if your pace since the window started would use it up before then, Ora also shows roughly when it runs out.

Ora uses the login each CLI already saved, so there is no API key or separate account to set up. It reads usage numbers only and opens the agent folders read-only.

Landing page: **https://ora-mac.vercel.app/**

## Supported agents

| Agent | Source | What Ora reads |
|---|---|---|
| Claude Code | `claude -p /usage`, `claude auth status` | 5-hour and weekly windows |
| Codex | `chatgpt.com/backend-api/wham/usage` with `~/.codex/auth.json` | 5-hour and weekly windows |
| Antigravity | `agy usage --json` | Gemini and Claude/GPT quotas |
| Grok | `grok usage --json` | Weekly or monthly quota |
| OpenCode | `opencode.ai/zen/go/v1/usage` with the login in `~/.local/share/opencode/opencode.db` | 5-hour, weekly, monthly |

The OpenCode database and the CLI folders are opened read-only. Ora never refreshes or writes the saved logins.

## Install

### Download

[Download Ora 0.2.0 for macOS](https://github.com/kayne-lee/ora/releases/download/v0.2.0/Ora.dmg) (Apple silicon).

The build is ad-hoc signed, not notarized. On first launch macOS may ask you to confirm; right-click the app and choose **Open**. The SHA-256 is in the [release notes](https://github.com/kayne-lee/ora/releases/tag/v0.2.0).

### Build from source

Requires **macOS 26** and the **Swift 6.2** toolchain.

```bash
git clone https://github.com/kayne-lee/ora.git
cd ora
./scripts/build-app.sh
open build/Ora.app
```

`build-app.sh` ad-hoc signs the bundle. That is what lets macOS register the app for notifications on your Mac; it is not a substitute for notarization.

After launch, click the ring in the menu bar, open **Settings → Accounts → + Add Account…**, and connect the login each CLI already has.

The first launch discovers accounts that are already signed in. If you add a new CLI later, add it from the same sheet.

## How it works

Each provider is small and isolated:

- `Sources/OraCore/Accounts/Providers/` reads one service's usage.
- `Sources/OraCore/Store/UsageStore.swift` refreshes accounts in parallel and caches the last snapshot.
- `Sources/Ora/Views/` is the menu bar label, popover, and Settings window.

Ora runs in the menu bar and shows in the Dock only while its Settings window is open. It uses SwiftUI, system materials, and a template menu bar image that adapts to light and dark menu bars.

## Privacy

- Ora reads token counts, limit percentages, plan names, and reset times. It doesn't read prompts or responses.
- It opens the agent folders and `opencode.db` read-only.
- It has no account of its own and sends no analytics or telemetry.
- Ora runs each CLI's own usage command, or calls the same usage endpoint that CLI uses. Nothing else goes over the network.

## Settings

- **General:** launch at login, refresh interval.
- **Accounts:** add, remove, and rename accounts; use a different config folder for Claude or Codex.
- **Alerts:** a notification when an account drops to 20% left and again at 5% left.

## Development

```bash
swift test
./scripts/build-app.sh     # release build + app bundle + ad-hoc signature
./scripts/make-dmg.sh      # the app packed into build/Ora.dmg, with its SHA-256
```

The landing page is static:

```bash
python3 -m http.server 4173 -d web
open http://localhost:4173
```

Project layout:

```
Sources/Ora/           menu bar app, popover, Settings
Sources/OraCore/       providers, models, store, cache, notifications
Tests/OraTests/        parser and provider tests with fixtures
web/                       static landing page (no build step)
scripts/build-app.sh       package and sign the app
scripts/make-dmg.sh        build the release DMG
Packaging/                 Info.plist and app icon
PRD.md                     original product notes
```

## Contributing

Issues and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). For security-sensitive reports, use [SECURITY.md](SECURITY.md), not a public issue.

## License

MIT © 2026 Kayne Lee. See [LICENSE](LICENSE).

Ora is not affiliated with Anthropic, OpenAI, Google, xAI, or OpenCode. Claude, Codex, Antigravity, Grok, and OpenCode are trademarks of their owners.
