#!/usr/bin/env bash
# mac-unity-grid installer: Ubuntu Unity-style 2x2 workspaces + window snapping for macOS
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
HS_DIR="$HOME/.hammerspoon"

echo "==> Checking Homebrew"
if ! command -v brew >/dev/null; then
  echo "Homebrew is required: https://brew.sh" >&2
  exit 1
fi

echo "==> Installing Hammerspoon and Rectangle"
brew install --cask hammerspoon rectangle

echo "==> Installing Hammerspoon config"
mkdir -p "$HS_DIR"
if [ -f "$HS_DIR/init.lua" ] && ! cmp -s "$HS_DIR/init.lua" "$REPO_DIR/init.lua"; then
  backup="$HS_DIR/init.lua.backup-$(date +%Y%m%d-%H%M%S)"
  cp "$HS_DIR/init.lua" "$backup"
  echo "    Existing config backed up to $backup"
fi
cp "$REPO_DIR/init.lua" "$HS_DIR/init.lua"

echo "==> Enabling Mission Control shortcuts Ctrl+1..4 (Switch to Desktop 1-4)"
for i in 0 1 2 3; do
  id=$((118 + i)); keycode=$((18 + i)); char=$((49 + i))
  defaults write com.apple.symbolichotkeys AppleSymbolicHotKeys -dict-add "$id" \
    "<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key><array><integer>$char</integer><integer>$keycode</integer><integer>262144</integer></array><key>type</key><string>standard</string></dict></dict>"
done
/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings -u 2>/dev/null || true

echo "==> Keeping Spaces in a fixed order (needed for the grid)"
defaults write com.apple.dock mru-spaces -bool false
killall Dock

echo "==> Setting Rectangle to Unity keys (Ctrl+Cmd+arrows)"
R=com.knollsoft.Rectangle
CTRL_CMD=1310720; CTRL_OPT_SHIFT=917504
defaults write $R alternateDefaultShortcuts -bool true
defaults write $R leftHalf   -dict keyCode -int 123 modifierFlags -int $CTRL_CMD
defaults write $R rightHalf  -dict keyCode -int 124 modifierFlags -int $CTRL_CMD
defaults write $R maximize   -dict keyCode -int 126 modifierFlags -int $CTRL_CMD
defaults write $R restore    -dict keyCode -int 125 modifierFlags -int $CTRL_CMD
# move top/bottom half off Ctrl+Opt+Up/Down so they don't clash with the grid keys
defaults write $R topHalf    -dict keyCode -int 126 modifierFlags -int $CTRL_OPT_SHIFT
defaults write $R bottomHalf -dict keyCode -int 125 modifierFlags -int $CTRL_OPT_SHIFT

echo "==> Starting apps"
killall Rectangle 2>/dev/null || true
killall Hammerspoon 2>/dev/null || true
sleep 1
open -a Rectangle
open -a Hammerspoon

cat <<'EOF'

Done! Two manual steps left:
  1. System Settings -> Privacy & Security -> Accessibility:
     switch ON Hammerspoon and Rectangle.
  2. Hammerspoon menu-bar icon -> Reload Config.
     (If Ctrl+Alt+arrows doesn't switch desktops, log out and back in once.)

Shortcuts:
  Ctrl+Alt+arrows        switch desktop in the 2x2 grid
  Ctrl+Alt+Shift+arrows  move the active window to that desktop
  Ctrl+Cmd+arrows        snap window (left/right half, maximise, restore)
EOF
