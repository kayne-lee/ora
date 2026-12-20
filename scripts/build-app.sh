#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_NAME="Ora"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
INFO_PLIST="$ROOT_DIR/Packaging/Info.plist"

if [ ! -f "$INFO_PLIST" ]; then
    echo "Error: Info.plist not found at $INFO_PLIST" >&2
    exit 1
fi

cd "$ROOT_DIR"

echo "Building $APP_NAME (release)..."
swift build -c release "$@"

BIN_DIR="$(swift build -c release "$@" --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"

if [ ! -f "$EXECUTABLE" ]; then
    echo "Error: Built executable not found at $EXECUTABLE" >&2
    exit 1
fi

echo "Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$EXECUTABLE" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

cp "$INFO_PLIST" "$CONTENTS_DIR/Info.plist"
# AppIcon.icon (light and dark) needs Xcode's actool; without it, fall back to the light-only .icns.
ICON_TMP="$(mktemp -d)"
if xcrun actool "$ROOT_DIR/Packaging/AppIcon.icon" --compile "$ICON_TMP" --platform macosx \
    --minimum-deployment-target 26.0 --app-icon AppIcon --output-partial-info-plist "$ICON_TMP/partial.plist" >/dev/null 2>&1; then
    cp "$ICON_TMP/Assets.car" "$ICON_TMP/AppIcon.icns" "$RESOURCES_DIR/"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$CONTENTS_DIR/Info.plist"
else
    echo "actool unavailable: using the light-only Packaging/AppIcon.icns"
    cp "$ROOT_DIR/Packaging/AppIcon.icns" "$RESOURCES_DIR/"
fi
rm -rf "$ICON_TMP"
printf 'APPL????' > "$CONTENTS_DIR/PkgInfo"

# Copy any non-test SwiftPM resource bundles emitted alongside the executable
shopt -s nullglob
BUNDLES=("$BIN_DIR"/*.bundle)
if [ "${#BUNDLES[@]}" -gt 0 ]; then
    for bundle in "${BUNDLES[@]}"; do
        bundle_name="$(basename "$bundle")"
        case "$bundle_name" in
            *Tests.bundle)
                continue
                ;;
        esac
        cp -R "$bundle" "$RESOURCES_DIR/"
    done
fi
shopt -u nullglob

# macOS only registers a signed bundle with the notification system. Ad-hoc signing is
# enough for a local build and keeps the bundle identity stable across rebuilds.
echo "Signing $APP_BUNDLE (ad-hoc)..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Successfully packaged: $APP_BUNDLE"
