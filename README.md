# mac-unity-grid

Ubuntu **Unity-style 2×2 workspaces and window snapping** for macOS.

macOS Spaces only sit in a row. This turns them into a 2×2 grid you move around with the
arrow keys, as in Ubuntu 16.04's Unity, with a grid pop-up, a menu-bar indicator and
"take this window with me".

## Features

| Shortcut | What it does |
|---|---|
| `Ctrl+Alt+←↑→↓` | Switch desktop in the 2×2 grid (with a Unity-style grid pop-up) |
| `Ctrl+Alt+Shift+←↑→↓` | Move the active window to that desktop and follow it |
| `Ctrl+Cmd+←/→` | Snap window to left / right half |
| `Ctrl+Cmd+↑ / ↓` | Maximise / restore |
| Drag window to edge/corner | Snap to half / quarter |

- **Menu-bar indicator**: a mini 2×2 grid showing your current desktop. Click it to jump.
- Automatically creates 4 desktops if you have fewer.

## Install

Requires macOS 14+ and [Homebrew](https://brew.sh).

```bash
git clone https://github.com/<your-username>/mac-unity-grid.git
cd mac-unity-grid
./install.sh
```

Then:
1. **System Settings → Privacy & Security → Accessibility**: switch on **Hammerspoon** and **Rectangle**.
2. Hammerspoon menu-bar icon → **Reload Config**.
3. If `Ctrl+Alt+arrows` doesn't switch desktops, log out and back in once.
4. If Rectangle asks about macOS tiling, choose **Disable in macOS**.

Your existing `~/.hammerspoon/init.lua`, if any, is backed up first.

## Uninstall

```bash
./uninstall.sh
```

## How it works

- Built on [Hammerspoon](https://www.hammerspoon.org) (Lua automation) and
  [Rectangle](https://rectangleapp.com) (snapping). It needs no SIP changes and no
  private frameworks.
- **Grid**: macOS desktops 1–4 are mapped to a 2×2 layout. The arrow keys work out the
  neighbouring cell and trigger macOS's own `Ctrl+N` "Switch to Desktop" shortcut.
- **Moving windows**: Apple blocks the direct "move window to Space" API, so the script
  presses on an empty spot in the title bar, switches desktop, then releases. For Chrome
  and Electron apps (VS Code), it reads the accessibility tree to avoid tabs and buttons.
  If no safe spot exists, it does nothing rather than tear off a tab.

## Known limits

- Desktops still switch with macOS's sideways slide animation.
- Moving windows doesn't work for full-screen windows, and may not work for apps
  without a draggable title bar.
- On notched MacBooks with many menu-bar apps, the indicator can hide behind the notch.
  Use [Ice](https://github.com/jordanbaird/Ice) to make room.
- Single display only (uses the main screen).

## License

MIT
