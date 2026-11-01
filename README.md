# GridSpaces

**Unity-style 2×2 workspaces for macOS.** A small native menu-bar app.

macOS lines up Spaces in a single row. GridSpaces arranges Desktops 1–4 as a 2×2 grid, as
in Ubuntu's Unity. You move around it with the arrow keys and can take the current
window with you. A frosted-glass HUD shows where you are.

## Features

| Shortcut | What it does |
|---|---|
| `⌃⌥ + ←↑→↓` | Switch to the neighbouring desktop in the grid |
| `⇧⌃⌥ + ←↑→↓` | Carry the focused window to that desktop |

- **Grid HUD**: a 300×300 frosted-glass panel in the centre of the screen. It shows four
  cards, highlights the active desktop with an accent tag and drop shadow, and shows icons
  of the apps on each desktop. It stays up while you hold `⌃⌥` and fades out 0.8s after
  you let go.
- **Vertical slides**: moving up or down slides the screen vertically instead of
  sideways (see *How it works*).
- **Menu-bar indicator**: a mini 2×2 grid with the current position (e.g. *Top-Left*).
  Click it to jump to any desktop, change the label style, turn on Launch at Login, or fix
  setup problems it detects.

## Install

Requires macOS 13 or later (vertical slides need macOS 14) and Apple's Command Line Tools.
The script offers to install the tools if they're missing. Xcode is not needed.

```bash
git clone https://github.com/sumeghp/gridspaces.git
cd gridspaces
./install.sh
```

Then:
1. Allow **Accessibility** and **Screen Recording** for GridSpaces when macOS asks
   (System Settings → Privacy & Security).
2. Quit GridSpaces from its menu and open it again from `~/Applications` so Screen Recording
   takes effect.
3. Make sure you have 4 desktops: open Mission Control and click **+**.
4. If `⌃⌥ + arrows` doesn't switch desktops, log out and back in once.

The installer also turns on macOS's `⌃1`–`⌃4` "Switch to Desktop" shortcuts and turns off
"Automatically rearrange Spaces based on most recent use", so the grid order stays fixed.

## Uninstall

```bash
./uninstall.sh
```

## How it works

macOS has no public API for Spaces, so GridSpaces combines a few well-known techniques:

- **Grid**: Desktops 1–4 map to a 2×2 layout. GridSpaces reads the current desktop through
  private CoreGraphics (SkyLight) calls, works out the neighbouring cell, and sends
  macOS's own `⌃N` "Switch to Desktop" shortcut.
- **Carrying windows**: Apple blocks direct "move window to Space" calls. GridSpaces instead
  holds the window's title bar just right of the traffic-light buttons, switches desktop,
  then lets go, the same trick Amethyst uses.
- **Vertical slides**: macOS always animates Spaces sideways. For up/down moves GridSpaces
  snapshots the screen with ScreenCaptureKit and covers it while the real switch happens.
  It then snapshots the new desktop, slides the two pictures vertically and uncovers the
  screen. This is why Screen Recording permission is needed.
- **Hot keys** use Carbon `RegisterEventHotKey`, so no keystroke monitoring is involved.

## Known limits

- Vertical slides add a short delay (about 0.1–0.2s) before the slide starts, and key
  presses during the slide are ignored. Carrying a window uses the normal sideways slide.
- Carrying windows doesn't work for full-screen windows. It may also fail for apps without
  a normal title bar.
- Built for a single display, using the desktops on the screen under the pointer.
- If another app (e.g. Rectangle) already uses `⌃⌥ + arrows`, GridSpaces's menu lists which
  shortcuts are taken.
- Each rebuild changes the app's ad-hoc signature, so macOS asks for permissions again.

## Troubleshooting

**Build fails with `redefinition of module 'SwiftBridging'`**: a leftover file from an
older Command Line Tools install. Move it aside and rebuild:

```bash
sudo mv /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap \
        /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap.old
```

If that doesn't help, reinstall the tools:
`sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install`.

## Previous version

The first version (then called griddy) was built on Hammerspoon and Rectangle, and also did window snapping.
It's preserved on the [`v1-hammerspoon`](https://github.com/sumeghp/gridspaces/tree/v1-hammerspoon) branch.
If you have it installed, run its `uninstall.sh` before installing this version.

## License

MIT
