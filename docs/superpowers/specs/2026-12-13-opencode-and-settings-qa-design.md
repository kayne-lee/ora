# OpenCode + Settings QA Design

**Date:** 2026-12-13
**Status:** Approved in chat

## Intent

Tokamak should show OpenCode beside the other agents, stop showing a percentage in the menu bar icon, and have its Settings window tested and fixed.

## Findings

- OpenCode v2.5.1 is installed at `~/.opencode/bin/opencode`; its data is `~/.local/share/opencode/opencode.db`.
- The OAuth access token already saved by OpenCode authorizes `GET https://opencode.ai/zen/go/v1/usage`, which returns `rolling`, `weekly`, and `monthly` windows with `percent` and `resetsAt`. Verified live (all 0% at the time).
- The menu bar `0%` came from Grok's weekly window being 100% used, not from OpenCode.
- Existing `OpenCodeSource.swift` is dead code and targets an older schema; it will not be used.

## Decisions

1. **OpenCode limits:** a new `OpenCodeUsageProvider` reads the saved OAuth token from `opencode.db` with the existing read-only SQLite helper, calls the official usage endpoint, and maps the three windows. No new key, no writes, no token logging. Missing or rejected token shows "Run opencode to sign in".
2. **Menu bar:** ring only. The percentage text and its `showPercentInMenuBar` preference/toggle are removed. Old preferences JSON still decodes because the extra key is ignored.
3. **Settings QA:**
   - Inline account rename commits on focus loss instead of only Enter.
   - Antigravity's not-found hint names `agy`, not `gemini`.
   - Enabling alerts when macOS permission is denied snaps the toggle off and explains why.
   - The refresh picker includes the 10-second value the store already permits.
4. **Discovery:** OpenCode appears in Add Account. Existing installs (discovery already ran) add it manually; new installs discover it on first launch.

## Non-goals

- Historical OpenCode usage, per-model charts, or cost estimates.
- Refreshing or writing OpenCode's OAuth token.
- Auto-adding services that a person removed.

## Verification

- Unit tests for the provider: window mapping, bearer header, missing token, 401/403/429/500, malformed JSON, network error, token read from a temp DB, discover.
- Preferences test: legacy JSON with `showPercentInMenuBar` still loads.
- `swift test` and `./scripts/build-app.sh`.
