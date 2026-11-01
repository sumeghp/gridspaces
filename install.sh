#!/usr/bin/env bash
# GridSpaces installer: builds GridSpaces.app, installs it into ~/Applications and launches it.
set -euo pipefail
cd "$(dirname "$0")"

BUNDLE_ID="in.sumegh.GridSpaces"
DEST="$HOME/Applications"

echo "==> Checking for the Swift compiler"
if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "    Not found. Installing Apple's Command Line Tools…"
  xcode-select --install || true
  echo "    Finish the installer window, then run ./install.sh again."
  exit 1
fi

if [ -f "$HOME/.hammerspoon/init.lua" ] && grep -q "griddy" "$HOME/.hammerspoon/init.lua"; then
  echo
  echo "!!  The old Hammerspoon version (griddy) is still installed and uses the same shortcuts."
  echo "    Remove it first, then run ./install.sh again:"
  echo "      mv ~/.hammerspoon/init.lua ~/.hammerspoon/init.lua.griddy-v1 && killall Hammerspoon"
  exit 1
fi

echo "==> Building GridSpaces.app"
APP="build/GridSpaces.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -O \
  -target "$(uname -m)-apple-macos13.0" \
  -framework Cocoa -framework Carbon -framework ServiceManagement -framework ScreenCaptureKit \
  -o "$APP/Contents/MacOS/GridSpaces" Sources/main.swift
cp Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"

echo "==> Installing into $DEST"
pkill -x GridSpaces 2>/dev/null || true
pkill -x Griddy 2>/dev/null || true          # brief earlier name
sleep 0.5
mkdir -p "$DEST"
rm -rf "$DEST/GridSpaces.app" "$DEST/Griddy.app"
cp -R "$APP" "$DEST/"
rm -rf build   # keep only one copy of the app on disk

echo "==> Enabling Mission Control shortcuts ⌃1–⌃4 (Switch to Desktop 1–4)"
for i in 0 1 2 3; do
  id=$((118 + i)); key=$((18 + i))
  defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "$id" \
    "<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>65535</integer><integer>$key</integer><integer>262144</integer></array><key>type</key><string>standard</string></dict></dict>"
done
/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u 2>/dev/null || true

echo "==> Keeping Spaces in a fixed order (needed for the grid)"
defaults write com.apple.dock mru-spaces -bool false
killall Dock 2>/dev/null || true

# A rebuilt app has a new signature, so clear old permission entries; macOS will ask again cleanly.
tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
tccutil reset ScreenCapture "$BUNDLE_ID" >/dev/null 2>&1 || true

open "$DEST/GridSpaces.app"
cat <<'EOF'

✅ GridSpaces is installed in ~/Applications and running (look for the 2×2 icon in your menu bar).
   1. Allow Accessibility and Screen Recording when macOS asks.
   2. Quit GridSpaces from its menu and open it again so Screen Recording takes effect.
   3. Make sure you have 4 desktops (Mission Control → +).
EOF
