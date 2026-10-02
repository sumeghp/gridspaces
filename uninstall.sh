#!/usr/bin/env bash
# Removes the mac-unity-grid config. Leaves Hammerspoon and Rectangle installed.
set -euo pipefail

HS_DIR="$HOME/.hammerspoon"
latest_backup="$(ls -t "$HS_DIR"/init.lua.backup-* 2>/dev/null | head -1 || true)"

if [ -n "$latest_backup" ]; then
  cp "$latest_backup" "$HS_DIR/init.lua"
  echo "Restored previous Hammerspoon config from $latest_backup"
else
  rm -f "$HS_DIR/init.lua"
  echo "Removed Hammerspoon config"
fi

defaults write com.apple.dock mru-spaces -bool true
killall Dock
killall Hammerspoon 2>/dev/null || true

cat <<'EOF'
Done. To remove the apps too:
  brew uninstall --cask hammerspoon rectangle
Ctrl+1..4 desktop shortcuts can be turned off in
System Settings -> Keyboard -> Keyboard Shortcuts -> Mission Control.
EOF
