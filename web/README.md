# Tokamak landing page

Static page. No build step, no framework, no analytics.

## Preview

```bash
python3 -m http.server 4173 -d web
open http://localhost:4173
open http://localhost:4173/demo.html
```

## Notes

- **Theme:** the actual app UI. A macOS menu bar scene, a Liquid Glass popover with the real account cards, the Settings window, and the same agent logos. System font stack (SF Pro on macOS), system blue accent, green/orange/red limit bars.
- **Light and dark:** follows `prefers-color-scheme`; the header toggle sets an explicit theme.
- **Demo:** `demo.html` is the short auto-playing scene used for the X clip: the popover opens, the Codex row shows its hover forecast, then it closes. `assets/demo.gif` is the recorded clip.
- **Hover forecast:** mockup rows show `% left`; hover, keyboard focus or a tap swaps in the reset time and, if it runs out first, the forecast, matching the app.
- **Download:** links to the `v0.1.1` Apple silicon DMG release asset. The app is ad-hoc signed, not notarized, so the page tells people to right-click → Open if macOS blocks it.
- **Open source:** links to the repo, releases, Discussions, issues, contributing, security, and the MIT license.
- **No claims that aren't in the app:** the copy describes the current providers, sources, and menu bar behavior.
- **No analytics:** the page has no scripts other than the local `app.js`.
- **Deployed:** https://tokamak-eight.vercel.app/ (Vercel).

## Assets

- `assets/appicon.png` — the app icon.
- `assets/logos/` — Claude, OpenAI, Antigravity, Grok, and OpenCode marks. The OpenCode mark is from [opencode.ai/brand](https://opencode.ai/brand). All are trademarks of their owners; Tokamak is not affiliated with them.
- `assets/hero.png` — README preview.
- `assets/og.png` — 1200×630 social card.
- `assets/demo.gif` — the X demo.
