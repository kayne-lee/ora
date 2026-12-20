#!/usr/bin/env bash
# Builds build/Ora.app (scripts/build-app.sh) and packs it into build/Ora.dmg with an Applications shortcut.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-app.sh"
STAGE="$(mktemp -d)"
ditto "$ROOT/build/Ora.app" "$STAGE/Ora.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$ROOT/build/Ora.dmg"
hdiutil create -volname Ora -srcfolder "$STAGE" -format UDZO -fs HFS+ "$ROOT/build/Ora.dmg" >/dev/null
rm -rf "$STAGE"
shasum -a 256 "$ROOT/build/Ora.dmg"
