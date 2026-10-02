require("hs.ipc") -- lets the `hs` terminal command talk to Hammerspoon
-- griddy: Unity-like grid for macOS. 2x2 workspace grid on Ctrl+Alt+arrows
-- Needs Mission Control shortcuts "Switch to Desktop 1-4" = Ctrl+1..4
local cols, rows = 2, 2

-- make sure there are 4 desktops on the main screen
local screen = hs.screen.mainScreen()
for _ = #hs.spaces.spacesForScreen(screen) + 1, cols * rows do
  hs.spaces.addSpaceToScreen(screen, false)
end

-- Unity-style grid preview: 2x2 overlay, current desktop highlighted
local preview, hideTimer
local function showGrid(active)
  local cell, gap = 90, 10
  local w, h = cols * cell + (cols + 1) * gap, rows * cell + (rows + 1) * gap
  local f = hs.screen.mainScreen():frame()
  if preview then preview:delete() end
  preview = hs.canvas.new({ x = f.x + (f.w - w) / 2, y = f.y + (f.h - h) / 2, w = w, h = h })
  preview:level(hs.canvas.windowLevels.overlay)
  preview:behavior(hs.canvas.windowBehaviors.canJoinAllSpaces)
  preview:appendElements({ type = "rectangle", roundedRectRadii = { xRadius = 14, yRadius = 14 },
    fillColor = { white = 0.1, alpha = 0.85 }, action = "fill" })
  for n = 1, cols * rows do
    local r, c = (n - 1) // cols, (n - 1) % cols
    preview:appendElements({ type = "rectangle",
      frame = { x = gap + c * (cell + gap), y = gap + r * (cell + gap), w = cell, h = cell },
      roundedRectRadii = { xRadius = 8, yRadius = 8 },
      fillColor = n == active and { red = 0.91, green = 0.33, blue = 0.13, alpha = 0.9 } -- Ubuntu orange
                                or { white = 1, alpha = 0.15 },
      action = "fill" })
  end
  preview:show()
  if hideTimer then hideTimer:stop() end
  hideTimer = hs.timer.doAfter(0.8, function() preview:hide(0.25) end)
end

local function targetFor(dr, dc)
  local spaces, cur = hs.spaces.spacesForScreen(), hs.spaces.focusedSpace()
  local i = 1
  for k, v in ipairs(spaces) do if v == cur then i = k end end
  local r, c = (i - 1) // cols, (i - 1) % cols
  r = math.max(0, math.min(rows - 1, r + dr))
  c = math.max(0, math.min(cols - 1, c + dc))
  return r * cols + c + 1, i
end

local function move(dr, dc)
  local target = targetFor(dr, dc)
  showGrid(target)
  hs.eventtap.keyStroke({"ctrl"}, tostring(target))
end

-- Find an empty, draggable title-bar spot. Chrome puts tabs there and VS Code puts buttons
-- there, so ask Accessibility what's under each candidate point and skip anything clickable.
local clickableRoles = { AXRadioButton = true, AXTab = true, AXButton = true, AXPopUpButton = true,
                         AXMenuButton = true, AXTextField = true, AXComboBox = true, AXCheckBox = true,
                         AXLink = true, AXSearchField = true }
-- Chrome's hit-test returns the tab-strip background even over a tab, so instead collect the
-- real rectangles of every tab/button near the top of the window and avoid them.
local function clickableRects(win)
  local f, rects = win:frame(), {}
  local function walk(el, depth)
    if depth > 10 then return end
    local p, s = el:attributeValue("AXPosition"), el:attributeValue("AXSize")
    if p and s and p.y > f.y + 60 then return end -- below the title bar: skip whole subtree
    if p and s and clickableRoles[el:attributeValue("AXRole") or ""] then
      table.insert(rects, { x1 = p.x - 6, x2 = p.x + s.w + 6, y1 = p.y, y2 = p.y + s.h })
    end
    for _, c in ipairs(el:attributeValue("AXChildren") or {}) do walk(c, depth + 1) end
  end
  walk(hs.axuielement.windowElement(win), 0)
  return rects
end

local function findGrabPoint(win)
  local app = win:application()
  local f, pid = win:frame(), app:pid()
  -- Chrome & Electron apps (VS Code) hide their accessibility tree until asked for it
  hs.axuielement.applicationElement(app):setAttributeValue("AXManualAccessibility", true)
  local rects = clickableRects(win)
  local zoom = win:zoomButtonRect()
  local left = zoom and (zoom.x + zoom.w + 15) or (f.x + 80)
  for _, dy in ipairs({ 6, 12 }) do
    local y = f.y + dy
    for x = f.x + f.w - 20, left, -10 do -- scan right-to-left: Chrome's empty strip is on the right
      local hit = false
      for _, r in ipairs(rects) do
        if x >= r.x1 and x <= r.x2 and y >= r.y1 and y <= r.y2 then hit = true break end
      end
      local el = not hit and hs.axuielement.systemElementAtPosition(x, y)
      if el and el:pid() == pid then return { x = x, y = y } end
    end
  end
  return nil -- no safe spot: better to do nothing than tear off a tab
end

-- Move focused window to neighbouring desktop and follow it (Unity's Ctrl+Alt+Shift+arrows).
-- Apple blocks the direct API, so we fake "hold title bar + Ctrl+N".
local function moveWindow(dr, dc)
  local win = hs.window.focusedWindow()
  local target, cur = targetFor(dr, dc)
  if not win or target == cur then return end
  local grab = findGrabPoint(win)
  if not grab then -- Chrome/Electron build their accessibility tree lazily on first request
    hs.timer.usleep(300000)
    grab = findGrabPoint(win)
  end
  if not grab then hs.alert.show("No empty title-bar spot to grab") return end
  local mouse = hs.mouse.absolutePosition()
  local E, T = hs.eventtap.event, hs.eventtap.event.types
  showGrid(target)
  E.newMouseEvent(T.leftMouseDown, grab):post()
  hs.timer.doAfter(0.05, function()
    E.newMouseEvent(T.leftMouseDragged, { x = grab.x + 2, y = grab.y }):post()
    hs.timer.doAfter(0.05, function()
      hs.eventtap.keyStroke({"ctrl"}, tostring(target))
      hs.timer.doAfter(0.4, function()
        E.newMouseEvent(T.leftMouseUp, { x = grab.x + 2, y = grab.y }):post()
        hs.mouse.absolutePosition(mouse)
      end)
    end)
  end)
end

hs.hotkey.bind({"ctrl", "alt", "shift"}, "left",  function() moveWindow(0, -1) end)
hs.hotkey.bind({"ctrl", "alt", "shift"}, "right", function() moveWindow(0,  1) end)
hs.hotkey.bind({"ctrl", "alt", "shift"}, "up",    function() moveWindow(-1, 0) end)
hs.hotkey.bind({"ctrl", "alt", "shift"}, "down",  function() moveWindow( 1, 0) end)

-- Menu-bar indicator: mini 2x2 grid with current desktop filled + its number
local function currentIndex()
  local cur = hs.spaces.focusedSpace()
  for k, v in ipairs(hs.spaces.spacesForScreen() or {}) do if v == cur then return k end end
  return 1
end

local function gridIcon(active)
  local cell, gap = 7, 2
  local size = cols * cell + (cols - 1) * gap
  local c = hs.canvas.new({ x = 0, y = 0, w = size, h = size })
  for n = 1, cols * rows do
    local r, col = (n - 1) // cols, (n - 1) % cols
    c:appendElements({ type = "rectangle",
      frame = { x = col * (cell + gap), y = r * (cell + gap), w = cell, h = cell },
      roundedRectRadii = { xRadius = 1.5, yRadius = 1.5 },
      fillColor = { white = 0, alpha = 1 }, strokeColor = { white = 0, alpha = 1 },
      strokeWidth = 1, action = n == active and "strokeAndFill" or "stroke" })
  end
  local img = c:imageFromCanvas():template(true) -- adapts to light/dark menu bar
  c:delete()
  return img
end

indicator = hs.menubar.new() -- global so it isn't garbage-collected
local function updateIndicator()
  local i = currentIndex()
  indicator:setIcon(gridIcon(i))
  indicator:setTitle(tostring(i))
end
indicator:setMenu(function()
  local items, cur = {}, currentIndex()
  for n = 1, cols * rows do
    table.insert(items, { title = "Desktop " .. n, checked = n == cur,
      fn = function() hs.eventtap.keyStroke({"ctrl"}, tostring(n)) end })
  end
  return items
end)
updateIndicator()
spaceWatcher = hs.spaces.watcher.new(function() hs.timer.doAfter(0.3, updateIndicator) end):start() -- global so it isn't garbage-collected

hs.hotkey.bind({"ctrl", "alt"}, "left",  function() move(0, -1) end)
hs.hotkey.bind({"ctrl", "alt"}, "right", function() move(0,  1) end)
hs.hotkey.bind({"ctrl", "alt"}, "up",    function() move(-1, 0) end)
hs.hotkey.bind({"ctrl", "alt"}, "down",  function() move( 1, 0) end)

hs.alert.show("Unity grid loaded")
