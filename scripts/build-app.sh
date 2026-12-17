#!/usr/bin/env bash
# Builds "dist/Show & Tell.app": both executables (ShowAndTell and show-and-tell-mcp) in Contents/MacOS, the Info.plist
# from Resources/, any SwiftPM resource bundles, ad-hoc signed. Safe to run again: the old bundle is replaced.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Show & Tell"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
CONFIG="${CONFIG:-release}"

echo "==> Building ($CONFIG)"
swift build -c "$CONFIG" --product ShowAndTell
swift build -c "$CONFIG" --product show-and-tell-mcp
BIN="$(swift build -c "$CONFIG" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# App icon: compile the editable Icon Composer document (Design/ShowAndTell.icon) into Assets.car + .icns.
ICON="$ROOT/Design/ShowAndTell.icon"
if [ -d "$ICON" ]; then
    xcrun actool "$ICON" --compile "$APP/Contents/Resources" --app-icon ShowAndTell --platform macosx \
        --minimum-deployment-target 26.0 --output-partial-info-plist "$APP/Contents/icon-partial.plist" \
        --output-format human-readable-text >/dev/null
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string ShowAndTell" "$APP/Contents/Info.plist" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Set :CFBundleIconName ShowAndTell" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string ShowAndTell" "$APP/Contents/Info.plist" 2>/dev/null \
        || /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile ShowAndTell" "$APP/Contents/Info.plist"
    rm -f "$APP/Contents/icon-partial.plist"
fi
cp "$BIN/ShowAndTell" "$APP/Contents/MacOS/ShowAndTell"
cp "$BIN/show-and-tell-mcp" "$APP/Contents/MacOS/show-and-tell-mcp"
chmod 755 "$APP/Contents/MacOS/ShowAndTell" "$APP/Contents/MacOS/show-and-tell-mcp"

# SwiftPM resource bundles (Bundle.module looks next to the executable). None today with FluidAudio's traits off,
# but copy whatever the build produced.
shopt -s nullglob
for bundle in "$BIN"/*.bundle "$BIN"/*.resources; do
    echo "    resources: $(basename "$bundle")"
    cp -R "$bundle" "$APP/Contents/MacOS/"
done
shopt -u nullglob

# Signature: the inner tool first, then the app. Set CODESIGN_IDENTITY (e.g. "Apple Development: You (TEAMID)", see
# `security find-identity -v -p codesigning`) to sign with a stable identity: Accessibility and Screen Recording then
# survive rebuilds. Without it the app is signed ad hoc, whose identity changes with every build, so macOS stops
# matching the old privacy entries even though System Settings still shows them switched on.
IDENTITY="${CODESIGN_IDENTITY:--}"
if [[ "$IDENTITY" == "-" ]]; then echo "==> Signing (ad-hoc)"; else echo "==> Signing ($IDENTITY)"; fi
codesign --force --sign "$IDENTITY" --identifier dev.showandtell.mcp "$APP/Contents/MacOS/show-and-tell-mcp"
codesign --force --deep --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Done: $APP"
echo "    MCP server: $APP/Contents/MacOS/show-and-tell-mcp"
if [[ "$IDENTITY" == "-" ]]; then
    BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist" 2>/dev/null || echo dev.showandtell.app)"
    echo
    echo "    Signed ad hoc: a rebuild no longer matches earlier Accessibility / Screen Recording grants."
    echo "    If the shortcut stops working, reset them and grant again from the setup window:"
    echo "      tccutil reset Accessibility $BUNDLE_ID"
    echo "      tccutil reset ScreenCapture $BUNDLE_ID"
    echo "    or sign with a stable identity: CODESIGN_IDENTITY=\"Apple Development: …\" scripts/build-app.sh"
fi
