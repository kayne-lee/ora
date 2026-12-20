# Landing page and README match the app

## Why

The landing page (`web/`) and `README.md` promise things the app does not do. People should see the app they will actually get.

## Goal

Every claim and mockup on the site and in the README describes the current app. No app code changes.

## Changes (each decided by the owner)

1. **Apple silicon only.** `scripts/build-app.sh` builds for the host arch only. Remove "Universal" and "Apple silicon + Intel":
   - `web/index.html:73` hero fine print: `Free · MIT · Apple silicon · macOS 26`
   - `web/index.html:410` download lede: "...0.1.1 is an Apple silicon build for macOS 26..."
   - `web/index.html:419` tag: `Apple silicon`
   - `web/index.html:421` fine print: drop "Apple silicon + Intel."
   - `README.md:34` and `web/README.md:18`: drop "universal" / "(Apple silicon + Intel)".
2. **Privacy wording.** Claude, Antigravity and Grok are read by running each CLI's own usage command; Codex and OpenCode call the usage endpoint that CLI uses. Replace the sentence at `web/index.html:401` and `README.md:71` with: "Tokamak runs each CLI's own usage command, or calls the same usage endpoint that CLI uses. Nothing else goes over the network."
3. **Antigravity card** (`web/index.html`, the "Open the ring" section): drop the "Google" plan badge; rows become the app's per-model labels, e.g. `Gemini Pro · 5h` and `Claude/GPT · Wk`, with the existing values.
4. **Popover refresh button**: add a refresh icon to the popover header mockup in `web/index.html` and `web/demo.html`, next to "Updated 3s", matching the app (`arrow.clockwise`). Emails stay out of the mockup.

## Non-goals

- No universal build, no app changes.
- Claude's extra "Weekly (Opus)" rows are not shown (minor; mockup stays simplified).
- No regeneration of `demo.gif`, `hero.png` or `og.png` screenshots.

## Approaches considered

- Change the site to match the app (chosen for all four).
- Change the app to match the site (rejected by the owner for #1 and #3).

## Check

Open `web/index.html` and `web/demo.html` in the browser, light and dark, and confirm the popover and Antigravity card render cleanly with no layout overflow.

# Time-to-limit forecast (app)

## Why

A percentage doesn't say whether you can finish the task in front of you. A run-out time does.

## Decided by the owner

- **Pace:** average since the window started: `usedPercent / (now - (resetsAt - windowMinutes))`. No stored history, works right after launch.
- **When:** only when the projected run-out comes before the window resets.
- **Where:** rows show only `86% left`. Hovering a row swaps that text for `Resets 1h 20m · out ~3:16 AM`; the forecast is orange, or red when the row is critical. (Revised after the first build had too much text.) On hover the text replaces both the bar and `% left` so it is never truncated; label (92 pt) and value (60 pt) columns are fixed so bars line up across rows.
- **Alerts:** none; popover only.

## Builder's calls

- No forecast until 10% of the window has passed, so early use doesn't cause false alarms.
- No forecast at 0% or 100% used, or without a reset time or window length.
- Run-out within a day shows the clock time; further out shows the weekday (`Tue`).
- Code: `RateLimitWindow.projectedRunOut(now:)`, `ResetFormatter.clockText(at:now:calendar:)`, `WindowRow` in `AccountCard.swift`. Tests in `UsageModelTests.swift` and `ResetFormatterTests.swift`.

## Non-goals

- Recent-pace (last 30 min) estimates, forecast notifications, and adding the forecast to the landing page.
