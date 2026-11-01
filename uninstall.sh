#!/usr/bin/env bash
# Removes Griddy (and the earlier GridSpaces prototype) from this Mac.
set -euo pipefail

BUNDLE_ID="in.sumegh.griddy"

pkill -x Griddy 2>/dev/null || true
pkill -x GridSpaces 2>/dev/null || true

rm -rf "$HOME/Applications/Griddy.app" "$HOME/Applications/GridSpaces.app"
for app in /Applications/Griddy.app /Applications/GridSpaces.app; do
  [ -e "$app" ] && sudo rm -rf "$app"
done
rm -rf "$(cd "$(dirname "$0")" && pwd)/build"

for id in "$BUNDLE_ID" in.sumegh.GridSpaces; do
  tccutil reset Accessibility "$id" >/dev/null 2>&1 || true
  tccutil reset ScreenCapture "$id" >/dev/null 2>&1 || true
  defaults delete "$id" >/dev/null 2>&1 || true
done

# Let macOS reorder Spaces by recent use again (its default).
defaults write com.apple.dock mru-spaces -bool true
killall Dock 2>/dev/null || true

cat <<'EOF'
Griddy removed.
The ⌃1–⌃4 desktop shortcuts are still on; turn them off in
System Settings → Keyboard → Keyboard Shortcuts → Mission Control if you like.
EOF
