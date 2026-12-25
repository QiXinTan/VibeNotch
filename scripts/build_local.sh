#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> Building VibeNotch (Personal Notebook: My Todos + Daily Diary)..."
swift build -c release

BUILD_DIR="$ROOT_DIR/.build/release"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vibenotch-build.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

APP_BUNDLE="$STAGE_DIR/VibeNotch.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

mkdir -p "$MACOS_DIR" "$RES_DIR"

cp "$BUILD_DIR/VibeNotch" "$MACOS_DIR/VibeNotch"

# Bundle built-in Star-Cat replaceable wallpapers
if [ -d "$ROOT_DIR/ClaudeIsland/Resources/Wallpapers" ]; then
  mkdir -p "$RES_DIR/Wallpapers"
  cp -R "$ROOT_DIR/ClaudeIsland/Resources/Wallpapers/." "$RES_DIR/Wallpapers/"
fi

# Build AppIcon.icns from upstream AppIcon.appiconset PNGs if present
APPICON_SRC="$ROOT_DIR/ClaudeIsland/Assets.xcassets/AppIcon.appiconset"
ICONSET_DIR="$STAGE_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
if [ -d "$APPICON_SRC" ] && command -v iconutil >/dev/null 2>&1; then
  [ -f "$APPICON_SRC/icon_16x16.png" ] && cp "$APPICON_SRC/icon_16x16.png" "$ICONSET_DIR/icon_16x16.png"
  [ -f "$APPICON_SRC/icon_32x32.png" ] && cp "$APPICON_SRC/icon_32x32.png" "$ICONSET_DIR/icon_16x16@2x.png" && cp "$APPICON_SRC/icon_32x32.png" "$ICONSET_DIR/icon_32x32.png"
  [ -f "$APPICON_SRC/icon_64x64.png" ] && cp "$APPICON_SRC/icon_64x64.png" "$ICONSET_DIR/icon_32x32@2x.png"
  [ -f "$APPICON_SRC/icon_128x128.png" ] && cp "$APPICON_SRC/icon_128x128.png" "$ICONSET_DIR/icon_128x128.png"
  [ -f "$APPICON_SRC/icon_256x256.png" ] && cp "$APPICON_SRC/icon_256x256.png" "$ICONSET_DIR/icon_128x128@2x.png" && cp "$APPICON_SRC/icon_256x256.png" "$ICONSET_DIR/icon_256x256.png"
  [ -f "$APPICON_SRC/icon_512x512.png" ] && cp "$APPICON_SRC/icon_512x512.png" "$ICONSET_DIR/icon_256x256@2x.png" && cp "$APPICON_SRC/icon_512x512.png" "$ICONSET_DIR/icon_512x512.png"
  [ -f "$APPICON_SRC/icon_1024x1024.png" ] && cp "$APPICON_SRC/icon_1024x1024.png" "$ICONSET_DIR/icon_512x512@2x.png"
  iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns" || true
fi
rm -rf "$ICONSET_DIR"

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>VibeNotch</string>
    <key>CFBundleExecutable</key>
    <string>VibeNotch</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.vibenotch.multi</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>VibeNotch</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.4.0-multi</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

echo "==> Ad-hoc signing VibeNotch.app..."
codesign --force --deep --sign - "$APP_BUNDLE"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
LEGACY_DIST_APP="$ROOT_DIR/dist/VibeNotch.app"
if [ -e "$LEGACY_DIST_APP" ]; then
  echo "==> Removing legacy duplicate bundle at $LEGACY_DIST_APP..."
  [ -x "$LSREGISTER" ] && "$LSREGISTER" -u "$LEGACY_DIST_APP" >/dev/null 2>&1 || true
  rm -rf "$LEGACY_DIST_APP"
fi

echo "==> Installing single canonical copy to ~/Applications/VibeNotch.app..."
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/VibeNotch.app"
mv "$APP_BUNDLE" "$HOME/Applications/VibeNotch.app"
xattr -dr com.apple.quarantine "$HOME/Applications/VibeNotch.app" 2>/dev/null || true
[ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$HOME/Applications/VibeNotch.app" >/dev/null 2>&1 || true

echo ""
echo "✅ VibeNotch (My Todos + Daily Diary) built & installed!"
echo "   App:    $HOME/Applications/VibeNotch.app"
echo "   Launch: open \"$HOME/Applications/VibeNotch.app\""
