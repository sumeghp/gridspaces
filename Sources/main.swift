// GridSpaces — Unity-style 2×2 grid for macOS Spaces. https://github.com/sumeghp/gridspaces
//
//   ⌃⌥ + Arrow        switch to the neighbouring Space in the grid
//   ⇧⌃⌥ + Arrow       carry the focused window to that Space
//   Menu bar icon     shows where you are; click to jump anywhere
//   Grid HUD          frosted-glass 2×2 overlay confirms each move
//   Vertical slides   up/down moves slide vertically (simulated over the system animation)
//
// macOS has no public API for Spaces, so this app:
//   • reads the current Space via private CoreGraphics (SkyLight) calls,
//   • switches Spaces by sending the built-in "Switch to Desktop N" shortcuts (⌃1–⌃4),
//   • moves windows by holding the window's title bar while switching (the same trick Amethyst uses),
//   • fakes vertical transitions by covering the screen with before/after snapshots and sliding them.

import Cocoa
import Carbon.HIToolbox
import ServiceManagement
import ScreenCaptureKit

// MARK: - Private Spaces API

@_silgen_name("_CGSDefaultConnection")
private func _CGSDefaultConnection() -> Int32

@_silgen_name("CGSGetActiveSpace")
private func CGSGetActiveSpace(_ cid: Int32) -> Int

@_silgen_name("CGSCopyManagedDisplaySpaces")
private func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> CFArray

@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ windowIDs: CFArray) -> CFArray?

// MARK: - Preferences

enum Prefs {
    static func bool(_ key: String, default value: Bool = true) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }
    static func set(_ key: String, _ value: Bool) { UserDefaults.standard.set(value, forKey: key) }

    static var hudEnabled: Bool { bool("hudEnabled") }
    static var verticalSlide: Bool { bool("verticalSlide") }
}

// MARK: - Grid model

enum Direction { case up, down, left, right }

enum Grid {
    static let names = ["Top-Left", "Top-Right", "Bottom-Left", "Bottom-Right"]
    static let short = ["TL", "TR", "BL", "BR"]

    /// Index layout:   0 1
    ///                 2 3
    static func neighbor(of index: Int, _ dir: Direction) -> Int? {
        var row = index / 2, col = index % 2
        switch dir {
        case .up: row -= 1
        case .down: row += 1
        case .left: col -= 1
        case .right: col += 1
        }
        guard (0...1).contains(row), (0...1).contains(col) else { return nil }
        return row * 2 + col
    }
}

struct SpaceSnapshot {
    /// 0-based desktop index on the active display, nil if a full-screen app is showing.
    let index: Int?
    /// Number of ordinary desktops (full-screen app Spaces excluded).
    let desktopCount: Int
    /// Managed Space IDs of those desktops, in order.
    let desktopIDs: [Int]
}

enum Spaces {
    static func snapshot() -> SpaceSnapshot {
        let cid = _CGSDefaultConnection()
        let active = CGSGetActiveSpace(cid)
        guard let displays = (CGSCopyManagedDisplaySpaces(cid) as NSArray) as? [[String: Any]] else {
            return SpaceSnapshot(index: nil, desktopCount: 0, desktopIDs: [])
        }
        var firstIDs: [Int] = []
        for (n, display) in displays.enumerated() {
            guard let spaces = display["Spaces"] as? [[String: Any]] else { continue }
            let desktopIDs = spaces
                .filter { ($0["type"] as? Int ?? 0) == 0 }        // 0 = desktop, 4 = full-screen app
                .compactMap { $0["ManagedSpaceID"] as? Int }
            if n == 0 { firstIDs = desktopIDs }
            if let i = desktopIDs.firstIndex(of: active) {
                return SpaceSnapshot(index: i, desktopCount: desktopIDs.count, desktopIDs: desktopIDs)
            }
            if spaces.contains(where: { ($0["ManagedSpaceID"] as? Int) == active }) {
                return SpaceSnapshot(index: nil, desktopCount: desktopIDs.count, desktopIDs: desktopIDs)
            }
        }
        return SpaceSnapshot(index: nil, desktopCount: firstIDs.count, desktopIDs: firstIDs)
    }
}

/// Which apps have windows on each of the first four desktops (front-most first, one entry per app).
enum WindowInventory {
    static func apps(on desktopIDs: [Int]) -> [[NSRunningApplication]] {
        var result = Array(repeating: [NSRunningApplication](), count: 4)
        guard !desktopIDs.isEmpty,
              let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return result }

        let cid = _CGSDefaultConnection()
        let me = getpid()
        var seen = Array(repeating: Set<pid_t>(), count: 4)
        var appCache: [pid_t: NSRunningApplication?] = [:]

        for w in info {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let wid = w[kCGWindowNumber as String] as? Int,
                  let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width > 80, bounds.height > 60
            else { continue }

            if appCache[pid] == nil { appCache[pid] = NSRunningApplication(processIdentifier: pid) }
            guard let app = appCache[pid] ?? nil, app.activationPolicy == .regular else { continue }

            guard let cf = CGSCopySpacesForWindows(cid, 0x7, [wid] as CFArray),
                  let spaces = (cf as NSArray) as? [Int] else { continue }
            for s in spaces {
                if let i = desktopIDs.firstIndex(of: s), i < 4, !seen[i].contains(pid) {
                    seen[i].insert(pid)
                    result[i].append(app)
                }
            }
        }
        return result
    }
}

// MARK: - System settings this app relies on

enum SystemSetup {
    /// Symbolic hot key IDs 118–121 are "Switch to Desktop 1–4"; key codes 18–21 are the 1–4 keys.
    static let desktopHotKeyIDs = [118, 119, 120, 121]
    static let desktopKeyCodes = [18, 19, 20, 21]
    static let controlMask = 262144

    static var desktopShortcutsEnabled: Bool {
        guard let all = UserDefaults(suiteName: "com.apple.symbolichotkeys")?
                .dictionary(forKey: "AppleSymbolicHotKeys") else { return false }
        for (i, id) in desktopHotKeyIDs.enumerated() {
            guard let entry = all[String(id)] as? [String: Any],
                  entry["enabled"] as? Bool == true,
                  let value = entry["value"] as? [String: Any],
                  let params = value["parameters"] as? [Int], params.count == 3,
                  params[1] == desktopKeyCodes[i], params[2] == controlMask
            else { return false }
        }
        return true
    }

    static func enableDesktopShortcuts() {
        for (i, id) in desktopHotKeyIDs.enumerated() {
            let xml = "<dict><key>enabled</key><true/><key>value</key><dict><key>parameters</key>"
                + "<array><integer>65535</integer><integer>\(desktopKeyCodes[i])</integer>"
                + "<integer>\(controlMask)</integer></array><key>type</key><string>standard</string></dict></dict>"
            run("/usr/bin/defaults", ["write", "com.apple.symbolichotkeys", "AppleSymbolicHotKeys", "-dict-add", String(id), xml])
        }
        run("/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings", ["-u"])
    }

    /// macOS reorders Spaces by recent use unless this is off — which would scramble the grid.
    static var autoRearrangeOn: Bool {
        UserDefaults(suiteName: "com.apple.dock")?.object(forKey: "mru-spaces") as? Bool ?? true
    }

    static func disableAutoRearrange() {
        run("/usr/bin/defaults", ["write", "com.apple.dock", "mru-spaces", "-bool", "false"])
        run("/usr/bin/killall", ["Dock"])
    }

    @discardableResult
    static func run(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 } catch { return false }
    }
}

// MARK: - Synthetic input

enum Synth {
    static func switchToDesktop(_ index: Int) {
        guard SystemSetup.desktopKeyCodes.indices.contains(index) else { return }
        let key = CGKeyCode(SystemSetup.desktopKeyCodes[index])
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) else { continue }
            e.flags = .maskControl
            e.post(tap: .cghidEventTap)
        }
    }

    static func mouse(_ type: CGEventType, at p: CGPoint, _ src: CGEventSource?) {
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { return }
        e.flags = []
        e.post(tap: .cghidEventTap)
    }
}

// MARK: - Window transport

enum WindowMover {
    private static var busy = false
    private static var axEnabledPIDs = Set<pid_t>()

    /// Roles that react to a click, so pressing there would not start a window drag.
    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXRadioButton",
        "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXLink", "AXTab", "AXTabGroup", "AXSlider",
        "AXSegmentedControl", "AXDisclosureTriangle", "AXIncrementor", "AXMenuBar", "AXMenuBarItem",
        "AXMenuItem", "AXImage", "AXCell", "AXRow", "AXOutline", "AXTable", "AXList", "AXScrollBar",
    ]

    static func moveFocusedWindow(to index: Int) {
        guard !busy, let app = NSWorkspace.shared.frontmostApplication else { NSSound.beep(); return }
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)

        // Chromium/Electron apps (Claude, VS Code, Slack, Chrome…) only expose their title-bar
        // controls once asked to; without that we can't tell buttons from empty title bar.
        if !axEnabledPIDs.contains(pid) && isChromiumBased(app) {
            axEnabledPIDs.insert(pid)
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(axApp, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            busy = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                busy = false
                WindowMover.moveFocusedWindow(to: index)
            }
            return
        }

        guard let window = element(axApp, kAXFocusedWindowAttribute),
              let grab = grabPoint(for: window, pid: pid)
        else { NSSound.beep(); return }

        busy = true
        let restore = CGEvent(source: nil)?.location
        let src = CGEventSource(stateID: .hidSystemState)

        Synth.mouse(.mouseMoved, at: grab, src)
        Synth.mouse(.leftMouseDown, at: grab, src)
        Synth.mouse(.leftMouseDragged, at: CGPoint(x: grab.x + 1, y: grab.y), src)
        Synth.mouse(.leftMouseDragged, at: grab, src)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            Synth.switchToDesktop(index)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                Synth.mouse(.leftMouseUp, at: grab, src)
                if let p = restore {
                    CGWarpMouseCursorPosition(p)
                    CGAssociateMouseAndMouseCursorPosition(1)
                }
                busy = false
            }
        }
    }

    private static func isChromiumBased(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL else { return false }
        let fw = url.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: fw.path)) ?? []
        return names.contains { $0.hasPrefix("Electron Framework") || $0.hasSuffix("Framework.framework") && $0.contains("Chrom") }
            || app.bundleIdentifier?.hasPrefix("com.google.Chrome") == true
            || app.bundleIdentifier?.hasPrefix("com.microsoft.edgemac") == true
            || app.bundleIdentifier?.hasPrefix("com.brave.Browser") == true
    }

    /// Finds an empty, draggable spot in the window's title bar: scans the top strip and asks
    /// Accessibility what sits under each point, skipping buttons, tabs, fields and the like.
    private static func grabPoint(for window: AXUIElement, pid: pid_t) -> CGPoint? {
        guard let pos = point(window, kAXPositionAttribute), let size = size(window, kAXSizeAttribute) else { return nil }
        let frame = CGRect(origin: pos, size: size)

        var startX = frame.minX + 80
        var rows: [CGFloat] = [frame.minY + 6, frame.minY + 14]
        if let zoom = element(window, kAXZoomButtonAttribute),
           let zp = point(zoom, kAXPositionAttribute), let zs = self.size(zoom, kAXSizeAttribute) {
            startX = zp.x + zs.width + 8
            rows.insert(zp.y + zs.height / 2, at: 0)
        }

        // Centre of the title bar first (usually the title or empty space), then sweep left → right.
        var xs: [CGFloat] = [frame.midX]
        var x = startX
        while x < frame.maxX - 40 { xs.append(x); x += 22 }

        let systemWide = AXUIElementCreateSystemWide()
        for y in rows {
            for x in xs {
                let p = CGPoint(x: x, y: y)
                if isDraggable(at: p, systemWide: systemWide, pid: pid) { return p }
            }
        }
        // Nothing clearly empty found: fall back to the old spot only if the app is a native one.
        if let zoom = element(window, kAXZoomButtonAttribute),
           let zp = point(zoom, kAXPositionAttribute), let zs = self.size(zoom, kAXSizeAttribute),
           !axEnabledPIDs.contains(pid) {
            return CGPoint(x: zp.x + zs.width + 8, y: zp.y + zs.height / 2)
        }
        return nil
    }

    private static func isDraggable(at p: CGPoint, systemWide: AXUIElement, pid: pid_t) -> Bool {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(p.x), Float(p.y), &hit) == .success,
              let el = hit else { return false }
        var hitPID: pid_t = 0
        AXUIElementGetPid(el, &hitPID)
        guard hitPID == pid else { return false }        // something else is covering the window

        var v: CFTypeRef?
        let role = AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &v) == .success ? (v as? String ?? "") : ""
        if interactiveRoles.contains(role) { return false }

        // An element inside a button/tab (e.g. its label or icon) isn't safe either.
        var parent: AXUIElement? = el
        for _ in 0..<3 {
            guard let current = parent, let up = element(current, kAXParentAttribute) else { break }
            var pr: CFTypeRef?
            let parentRole = AXUIElementCopyAttributeValue(up, kAXRoleAttribute as CFString, &pr) == .success ? (pr as? String ?? "") : ""
            if ["AXButton", "AXTab", "AXTabGroup", "AXLink", "AXRadioButton", "AXPopUpButton", "AXMenuButton"].contains(parentRole) { return false }
            if parentRole == "AXWindow" { break }
            parent = up
        }
        return true
    }

    private static func element(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let val = v,
              CFGetTypeID(val) == AXUIElementGetTypeID() else { return nil }
        return (val as! AXUIElement)
    }

    private static func point(_ el: AXUIElement, _ attr: String) -> CGPoint? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let val = v,
              CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(val as! AXValue, .cgPoint, &p) ? p : nil
    }

    private static func size(_ el: AXUIElement, _ attr: String) -> CGSize? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let val = v,
              CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(val as! AXValue, .cgSize, &s) ? s : nil
    }
}

// MARK: - Global hot keys (Carbon — needs no extra permission)

final class HotKeys {
    static let shared = HotKeys()
    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var nextID: UInt32 = 1

    func install() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hk)
            if status == noErr { HotKeys.shared.fire(hk.id) }
            return noErr
        }, 1, &spec, nil, nil)
    }

    @discardableResult
    func register(keyCode: Int, modifiers: Int, _ handler: @escaping () -> Void) -> Bool {
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4752_5350), id: id) // 'GRSP'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hkID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let r = ref else { return false }
        refs.append(r)
        handlers[id] = handler
        return true
    }

    private func fire(_ id: UInt32) { handlers[id]?() }
}

// MARK: - Screen helpers

enum Screens {
    /// The screen under the mouse pointer (where the user is looking), falling back to the main screen.
    static var active: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    }

    static let overlayLevel = NSWindow.Level.screenSaver
    static let hudLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    static let everySpace: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
}

// MARK: - Grid HUD

final class HUDGridView: NSView {
    var active: Int?
    var desktopCount = 4
    var apps: [[NSRunningApplication]] = Array(repeating: [], count: 4)

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let pad: CGFloat = 18, gap: CGFloat = 12
        let w = (bounds.width - pad * 2 - gap) / 2
        let h = (bounds.height - pad * 2 - gap) / 2
        for i in 0..<4 {
            let r = CGFloat(i / 2), c = CGFloat(i % 2)
            drawCard(i, in: NSRect(x: pad + c * (w + gap), y: pad + r * (h + gap), width: w, height: h))
        }
    }

    private func drawCard(_ i: Int, in rect: NSRect) {
        let isActive = i == active
        let exists = i < desktopCount
        let radius: CGFloat = 10

        // Fill (+ drop shadow for the active card)
        NSGraphicsContext.saveGraphicsState()
        if isActive {
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 12
            shadow.shadowOffset = NSSize(width: 0, height: -3)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
            shadow.set()
            NSColor.controlAccentColor.withAlphaComponent(0.30).setFill()
        } else {
            NSColor.white.withAlphaComponent(exists ? 0.05 : 0.02).setFill()
        }
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()

        // Border
        let lw: CGFloat = isActive ? 2 : 1
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: lw / 2, dy: lw / 2), xRadius: radius, yRadius: radius)
        border.lineWidth = lw
        if isActive {
            NSColor.white.withAlphaComponent(0.95).setStroke()
        } else {
            NSColor.black.withAlphaComponent(0.45).setStroke()
            if !exists { border.setLineDash([4, 3], count: 2, phase: 0) }
        }
        border.stroke()

        // Accent tag
        if isActive {
            let tag = "ACTIVE" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9, weight: .heavy),
                .foregroundColor: NSColor.white,
                .kern: 0.8,
            ]
            let size = tag.size(withAttributes: attrs)
            let pill = NSRect(x: rect.minX + 10, y: rect.minY + 10, width: size.width + 12, height: 16)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 8, yRadius: 8).fill()
            tag.draw(at: NSPoint(x: pill.minX + 6, y: pill.midY - size.height / 2), withAttributes: attrs)
        }

        // Labels
        let textAlpha: CGFloat = isActive ? 1 : (exists ? 0.65 : 0.3)
        ("Space \(i + 1)" as NSString).draw(
            at: NSPoint(x: rect.minX + 11, y: rect.minY + 32),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: isActive ? .semibold : .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(textAlpha),
            ])
        ((exists ? Grid.names[i] : "Not created") as NSString).draw(
            at: NSPoint(x: rect.minX + 11, y: rect.minY + 52),
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(textAlpha * 0.7),
            ])

        // App icons for windows on this desktop
        guard exists, i < apps.count, !apps[i].isEmpty else { return }
        let icon: CGFloat = 20, spacing: CGFloat = 4
        let maxIcons = max(1, Int((rect.width - 20 + spacing) / (icon + spacing)))
        let list = apps[i]
        let shown = list.count > maxIcons ? maxIcons - 1 : list.count
        var x = rect.minX + 10
        let y = rect.maxY - icon - 9
        for app in list.prefix(shown) {
            app.icon?.draw(in: NSRect(x: x, y: y, width: icon, height: icon), from: .zero,
                           operation: .sourceOver, fraction: isActive ? 1 : 0.75,
                           respectFlipped: true, hints: nil)
            x += icon + spacing
        }
        if list.count > shown {
            ("+\(list.count - shown)" as NSString).draw(
                at: NSPoint(x: x + 2, y: y + 3),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.white.withAlphaComponent(textAlpha * 0.8),
                ])
        }
    }
}

final class HUD {
    static let shared = HUD()

    private var panel: NSPanel?
    private var grid: HUDGridView?
    private var visible = false
    private var lastActivity = Date.distantPast
    private var timer: Timer?

    private let size = NSSize(width: 300, height: 300)
    private let idleDelay: TimeInterval = 0.8

    /// Show (or update) the HUD highlighting `active`.
    func show(active: Int?, snapshot: SpaceSnapshot) {
        guard Prefs.hudEnabled else { return }
        let panel = makePanelIfNeeded()
        fill(active: active, snapshot: snapshot)

        if let screen = Screens.active {
            let f = screen.frame
            panel.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2))
        }
        lastActivity = Date()

        if !visible {
            visible = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 1
        }
        startTimer()
    }

    /// Refresh contents if the HUD is on screen (e.g. after the Space actually changed).
    func refreshIfVisible(snapshot: SpaceSnapshot) {
        guard visible else { return }
        fill(active: snapshot.index, snapshot: snapshot)
    }

    private func fill(active: Int?, snapshot: SpaceSnapshot) {
        guard let grid else { return }
        grid.active = active
        grid.desktopCount = snapshot.desktopCount
        grid.apps = WindowInventory.apps(on: snapshot.desktopIDs)
        grid.needsDisplay = true
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        // Stay up while ⌃⌥ is held; otherwise fade after a short idle period.
        let mods = NSEvent.modifierFlags
        let held = mods.contains(.control) && mods.contains(.option)
        if held { return }
        if Date().timeIntervalSince(lastActivity) >= idleDelay { hide() }
    }

    private func hide() {
        timer?.invalidate()
        timer = nil
        guard visible, let panel else { return }
        visible = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            if self?.visible == false { panel.orderOut(nil) }
        })
    }

    private func makePanelIfNeeded() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = Screens.hudLevel
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = Screens.everySpace
        p.appearance = NSAppearance(named: .vibrantDark)

        let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.maskImage = HUD.roundedMask(radius: 16)

        let g = HUDGridView(frame: fx.bounds)
        g.autoresizingMask = [.width, .height]
        fx.addSubview(g)

        p.contentView = fx
        p.invalidateShadow()
        panel = p
        grid = g
        return p
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let img = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { r in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            return true
        }
        img.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        img.resizingMode = .stretch
        return img
    }
}

// MARK: - Spatial (vertical) transitions

@available(macOS 14.0, *)
enum ScreenGrab {
    /// Captures `screen`, leaving out GridSpaces's own windows (HUD, transition overlay).
    static func capture(_ screen: NSScreen, completion: @escaping (CGImage?) -> Void) {
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            completion(nil); return
        }
        let scale = screen.backingScaleFactor
        let width = Int(screen.frame.width * scale), height = Int(screen.frame.height * scale)
        let me = getpid()

        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
            guard let content, let display = content.displays.first(where: { $0.displayID == displayID }) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let mine = content.windows.filter { $0.owningApplication?.processID == me }
            let filter = SCContentFilter(display: display, excludingWindows: mine)
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, _ in
                DispatchQueue.main.async { completion(image) }
            }
        }
    }
}

/// macOS always slides Spaces sideways. For up/down moves we cover the screen with a snapshot,
/// let the real switch happen underneath, then slide old → new vertically and uncover.
final class SpatialTransition {
    private(set) var busy = false
    private var overlay: NSWindow?
    private var oldLayer: CALayer?
    private var onSpaceChanged: (() -> Void)?

    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    func perform(_ dir: Direction, switchSpace: @escaping () -> Void) {
        guard Prefs.verticalSlide, dir == .up || dir == .down, Self.hasPermission, let screen = Screens.active else {
            switchSpace(); return
        }
        if #available(macOS 14.0, *) {
            vertical(dir, on: screen, switchSpace: switchSpace)
        } else {
            switchSpace()
        }
    }

    /// Call from the active-Space-changed notification.
    func spaceDidChange() {
        if let next = onSpaceChanged {
            onSpaceChanged = nil
            next()
        }
    }

    @available(macOS 14.0, *)
    private func vertical(_ dir: Direction, on screen: NSScreen, switchSpace: @escaping () -> Void) {
        busy = true
        ScreenGrab.capture(screen) { [weak self] before in
            guard let self else { return }
            guard let before else { self.busy = false; switchSpace(); return }

            self.showOverlay(on: screen, image: before)

            var done = false
            let afterSwitch = { [weak self] in
                guard let self, !done else { return }
                done = true
                // Give the new Space a moment to draw, then capture it and slide.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    ScreenGrab.capture(screen) { after in
                        if let after { self.slide(dir, to: after) } else { self.finish() }
                    }
                }
            }
            self.onSpaceChanged = afterSwitch
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                // Safety net if the change notification never arrives.
                if self?.onSpaceChanged != nil { self?.onSpaceChanged = nil; afterSwitch() }
            }
            switchSpace()
        }
    }

    private func showOverlay(on screen: NSScreen, image: CGImage) {
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
        w.setFrame(screen.frame, display: false)
        w.level = Screens.overlayLevel
        w.isOpaque = true
        w.backgroundColor = .black
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        w.collectionBehavior = Screens.everySpace

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        let layer = CALayer()
        layer.frame = view.bounds
        layer.contents = image
        layer.contentsGravity = .resize
        view.layer?.addSublayer(layer)
        w.contentView = view

        w.orderFrontRegardless()
        overlay = w
        oldLayer = layer
    }

    private func slide(_ dir: Direction, to image: CGImage) {
        guard let root = overlay?.contentView?.layer, let oldLayer else { finish(); return }
        let h = root.bounds.height
        // Layer space is y-up: moving down the grid pushes content up (+y), moving up pushes it down.
        let shift: CGFloat = dir == .down ? h : -h

        let newLayer = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        newLayer.frame = root.bounds.offsetBy(dx: 0, dy: -shift)
        newLayer.contents = image
        newLayer.contentsGravity = .resize
        root.addSublayer(newLayer)
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.38)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1))
        CATransaction.setCompletionBlock { [weak self] in self?.finish() }
        oldLayer.position.y += shift
        newLayer.position.y += shift
        CATransaction.commit()
    }

    private func finish() {
        overlay?.orderOut(nil)
        overlay = nil
        oldLayer = nil
        busy = false
    }
}

// MARK: - Menu bar icon

enum Icon {
    static func grid(active: Int?, size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            let inset = size * 0.08, gap = size * 0.12
            let cell = (size - inset * 2 - gap) / 2
            let lw: CGFloat = 1.2
            NSColor.black.setFill()
            NSColor.black.setStroke()
            for i in 0..<4 {
                let r = CGFloat(i / 2), c = CGFloat(i % 2)
                let rect = NSRect(x: inset + c * (cell + gap), y: inset + r * (cell + gap), width: cell, height: cell)
                let path = NSBezierPath(roundedRect: rect.insetBy(dx: lw / 2, dy: lw / 2),
                                        xRadius: cell * 0.22, yRadius: cell * 0.22)
                if i == active { path.fill() } else { path.lineWidth = lw; path.stroke() }
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}

// MARK: - App

enum LabelStyle: Int { case iconOnly = 0, short = 1, full = 2 }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var snapshot = SpaceSnapshot(index: nil, desktopCount: 0, desktopIDs: [])
    private var failedHotKeys: [String] = []
    private let transition = SpatialTransition()

    private var labelStyle: LabelStyle {
        get {
            if UserDefaults.standard.object(forKey: "labelStyle") == nil { return .full }
            return LabelStyle(rawValue: UserDefaults.standard.integer(forKey: "labelStyle")) ?? .full
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "labelStyle"); updateButton() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        HotKeys.shared.install()
        registerHotKeys()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        refresh()
        if !AXIsProcessTrusted() { requestAccessibility() }
        if Prefs.verticalSlide && !SpatialTransition.hasPermission { CGRequestScreenCaptureAccess() }
    }

    // MARK: Hot keys

    private func registerHotKeys() {
        let arrows: [(Int, Direction, String)] = [
            (kVK_UpArrow, .up, "↑"), (kVK_DownArrow, .down, "↓"),
            (kVK_LeftArrow, .left, "←"), (kVK_RightArrow, .right, "→"),
        ]
        let nav = controlKey | optionKey
        for (key, dir, glyph) in arrows {
            if !HotKeys.shared.register(keyCode: key, modifiers: nav, { [weak self] in self?.navigate(dir) }) {
                failedHotKeys.append("⌃⌥\(glyph)")
            }
            if !HotKeys.shared.register(keyCode: key, modifiers: nav | shiftKey, { [weak self] in self?.carryWindow(dir) }) {
                failedHotKeys.append("⇧⌃⌥\(glyph)")
            }
        }
    }

    private func navigate(_ dir: Direction) {
        guard !transition.busy else { return }
        snapshot = Spaces.snapshot()
        guard let current = snapshot.index else {
            HUD.shared.show(active: nil, snapshot: snapshot)
            return
        }
        guard let target = Grid.neighbor(of: current, dir), target < snapshot.desktopCount else {
            HUD.shared.show(active: current, snapshot: snapshot)   // at the edge: just show where you are
            return
        }
        HUD.shared.show(active: target, snapshot: snapshot)
        guard ensureTrusted() else { return }
        transition.perform(dir) { Synth.switchToDesktop(target) }
    }

    private func carryWindow(_ dir: Direction) {
        guard !transition.busy else { return }
        snapshot = Spaces.snapshot()
        guard let current = snapshot.index, let target = Grid.neighbor(of: current, dir) else { return }
        guard target < snapshot.desktopCount else { NSSound.beep(); return }
        guard ensureTrusted() else { return }
        HUD.shared.show(active: target, snapshot: snapshot)
        WindowMover.moveFocusedWindow(to: target)
    }

    private func go(to target: Int) {
        guard target < snapshot.desktopCount else { NSSound.beep(); return }
        guard ensureTrusted() else { return }
        Synth.switchToDesktop(target)
    }

    // MARK: Status item

    @objc private func spaceChanged() {
        refresh()
        transition.spaceDidChange()
        HUD.shared.refreshIfVisible(snapshot: snapshot)
    }

    private func refresh() {
        snapshot = Spaces.snapshot()
        updateButton()
    }

    private func updateButton() {
        guard let button = statusItem?.button else { return }
        button.image = Icon.grid(active: snapshot.index, size: 16)
        let name = snapshot.index.map { Grid.names[$0] } ?? "Full Screen"
        let label: String
        switch labelStyle {
        case .iconOnly: label = ""
        case .short: label = snapshot.index.map { Grid.short[$0] } ?? "FS"
        case .full: label = name
        }
        button.title = label.isEmpty ? "" : " " + label
        button.toolTip = "GridSpaces — \(name)"
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()

        let where_ = snapshot.index.map { "\(Grid.names[$0]) · Desktop \($0 + 1)" } ?? "Full-screen app"
        addInfo("GridSpaces — \(where_)")
        menu.addItem(.separator())

        for i in 0..<4 {
            let item = NSMenuItem(title: "\(Grid.names[i])   Desktop \(i + 1)",
                                  action: #selector(jump(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.image = Icon.grid(active: i, size: 14)
            item.state = snapshot.index == i ? .on : .off
            item.isEnabled = i < snapshot.desktopCount
            menu.addItem(item)
        }

        menu.addItem(.separator())
        addInfo("⌃⌥ + arrows: move around the grid")
        addInfo("⇧⌃⌥ + arrows: take the window with you")

        // Setup problems, if any
        var problems: [NSMenuItem] = []
        if !AXIsProcessTrusted() {
            problems.append(action("⚠︎ Grant Accessibility Access…", #selector(openAccessibility)))
        }
        if Prefs.verticalSlide && !SpatialTransition.hasPermission {
            problems.append(action("⚠︎ Allow Screen Recording (for vertical slides)…", #selector(openScreenRecording)))
        }
        if !SystemSetup.desktopShortcutsEnabled {
            problems.append(action("⚠︎ Enable “Switch to Desktop 1–4” Shortcuts", #selector(enableShortcuts)))
        }
        if SystemSetup.autoRearrangeOn {
            problems.append(action("⚠︎ Stop macOS Rearranging Spaces", #selector(stopRearranging)))
        }
        if snapshot.desktopCount < 4 {
            problems.append(action("⚠︎ Only \(snapshot.desktopCount) desktop(s) — add more in Mission Control…",
                                   #selector(openMissionControl)))
        }
        if !failedHotKeys.isEmpty {
            let item = NSMenuItem(title: "⚠︎ Taken by another app: \(failedHotKeys.joined(separator: " "))",
                                  action: nil, keyEquivalent: "")
            item.isEnabled = false
            problems.append(item)
        }
        if !problems.isEmpty {
            menu.addItem(.separator())
            problems.forEach { menu.addItem($0) }
        }

        // Preferences
        menu.addItem(.separator())
        let hud = action("Show Grid HUD When Switching", #selector(toggleHUD))
        hud.state = Prefs.hudEnabled ? .on : .off
        menu.addItem(hud)

        let preview = action("Preview Grid HUD", #selector(previewHUD))
        preview.isEnabled = Prefs.hudEnabled
        menu.addItem(preview)

        let slide = action("Vertical Slide for Up/Down", #selector(toggleSlide))
        slide.state = Prefs.verticalSlide ? .on : .off
        menu.addItem(slide)

        let labelMenu = NSMenu()
        for (title, style) in [("Icon Only", LabelStyle.iconOnly), ("Short (TL)", .short), ("Full (Top-Left)", .full)] {
            let item = NSMenuItem(title: title, action: #selector(setLabel(_:)), keyEquivalent: "")
            item.target = self
            item.tag = style.rawValue
            item.state = labelStyle == style ? .on : .off
            labelMenu.addItem(item)
        }
        let labelItem = NSMenuItem(title: "Menu Bar Label", action: nil, keyEquivalent: "")
        labelItem.submenu = labelMenu
        menu.addItem(labelItem)

        let login = action("Launch at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit GridSpaces", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func addInfo(_ title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    private func action(_ title: String, _ sel: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        item.target = self
        return item
    }

    // MARK: Menu actions

    @objc private func jump(_ sender: NSMenuItem) {
        snapshot = Spaces.snapshot()
        // Let the menu close before the Space animation starts.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.go(to: sender.tag) }
    }

    @objc private func toggleHUD() { Prefs.set("hudEnabled", !Prefs.hudEnabled) }

    @objc private func previewHUD() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            self.snapshot = Spaces.snapshot()
            HUD.shared.show(active: self.snapshot.index, snapshot: self.snapshot)
        }
    }

    @objc private func toggleSlide() {
        let on = !Prefs.verticalSlide
        Prefs.set("verticalSlide", on)
        if on && !SpatialTransition.hasPermission { CGRequestScreenCaptureAccess() }
    }

    @objc private func setLabel(_ sender: NSMenuItem) {
        labelStyle = LabelStyle(rawValue: sender.tag) ?? .full
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            alert("Couldn’t change Launch at Login", error.localizedDescription)
        }
    }

    @objc private func enableShortcuts() {
        SystemSetup.enableDesktopShortcuts()
        if SystemSetup.desktopShortcutsEnabled {
            alert("Desktop shortcuts enabled",
                  "⌃1–⌃4 now switch to Desktops 1–4. If switching doesn’t work yet, log out and back in once.")
        } else {
            alert("Please enable them manually",
                  "System Settings → Keyboard → Keyboard Shortcuts → Mission Control → tick “Switch to Desktop 1” to “Switch to Desktop 4” (⌃1–⌃4).")
        }
    }

    @objc private func stopRearranging() {
        SystemSetup.disableAutoRearrange()
    }

    @objc private func openMissionControl() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
    }

    @objc private func openAccessibility() {
        requestAccessibility()
        openPrivacyPane("Privacy_Accessibility")
    }

    @objc private func openScreenRecording() {
        CGRequestScreenCaptureAccess()
        openPrivacyPane("Privacy_ScreenCapture")
    }

    // MARK: Helpers

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func ensureTrusted() -> Bool {
        if AXIsProcessTrusted() { return true }
        requestAccessibility()
        return false
    }

    private func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
