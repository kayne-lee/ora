# Tokamak landing page

Static page. No build step, no framework, no analytics.

## Preview

```bash
python3 -m http.server 4173 -d web
open http://localhost:4173
```

## Notes

- **Theme:** flat graphite hero, light concrete body, safety-orange ring, no gradients, no glass cards, no bento grid, no stock 3D.
- **Type:** Instrument Sans (400–700) and IBM Plex Mono (400/500), self-hosted from Google Fonts. Both are OFL.
- **Data:** the hero readout is example data. Rows are clickable/focusable; the ring, number, and reset time update.
- **Product marks:** the Claude, OpenAI, Antigravity, and Grok marks come from the app's bundled logos. The OpenCode mark comes from [opencode.ai/brand](https://opencode.ai/brand). All are trademarks of their owners; Tokamak is not affiliated with them.
- **Fonts:** Instrument Sans and IBM Plex Mono are SIL OFL 1.1. The license files live in `assets/fonts/`.
- **Download:** the page links to the `v0.1.0` universal DMG release asset. The app is ad-hoc signed, not notarized, so the page tells people to right-click → Open if macOS blocks it.
- **Open source:** the footer links to the repo, releases, Discussions, issues, contributing, security, and the MIT license.
- **No claims that aren't in the app:** the copy describes the current providers, sources, and menu bar behavior.
- **No analytics:** the page has no scripts other than the local `app.js`.
- **Deployed:** https://tokamak-eight.vercel.app/ (Vercel) and the GitHub Pages mirror.
