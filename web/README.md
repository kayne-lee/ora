# Ora landing page

A static page with no build step or framework.

## Preview

```bash
python3 -m http.server 4173 -d web
open http://localhost:4173
open http://localhost:4173/demo.html
```

## Notes

- The page mirrors the app: a macOS menu bar scene, the popover with real account cards, the Settings window, and the same agent logos. It uses the system font stack (SF Pro on macOS), the system blue accent, and green, orange and red limit bars.
- Light and dark follow `prefers-color-scheme`; the header toggle sets an explicit theme.
- `demo.html` is the short auto-playing scene behind `assets/demo.gif`: the popover opens, the Codex row shows its hover forecast, then it closes.
- Mockup rows show `% left`. Hover, keyboard focus or a tap swaps in the reset time and, when a limit would run out first, the forecast, as in the app.
- Download links point to the `v0.1.1` Apple silicon DMG. The app is ad-hoc signed and not notarized, so the page tells people to right-click the app and choose Open if macOS blocks it.
- The page links to the repo, releases, Discussions, issues, contributing, security, and the MIT license.
- Copy describes only what the app does today: its providers, sources, and menu bar behavior.
- There is no analytics; the only script is the local `app.js`.
- Deployed on Vercel at https://tokamak-eight.vercel.app/.

## Assets

- `assets/appicon.png`: the app icon.
- `assets/logos/`: Claude, OpenAI, Antigravity, Grok, and OpenCode marks. The OpenCode mark is from [opencode.ai/brand](https://opencode.ai/brand). All are trademarks of their owners; Ora is not affiliated with them.
- `assets/hero.png`: README preview.
- `assets/og.png`: 1200×630 social card.
- `assets/demo.gif`: the X demo.
