local config = require("lib.config")
local root = config.root

-- true: global entries go through qs ipc instead of the shortcut protocol.
local USE_IPC_FALLBACK = false

local function quote(text)
  return "'" .. tostring(text):gsub("'", "'\\''") .. "'"
end

local function exec_cmd(fn, ...)
  local command = "qs ipc -p " .. quote(root .. "/quickshell/shell.qml") .. " call hyprqs " .. quote(fn)
  for _, value in ipairs({ ... }) do
    command = command .. " " .. quote(value)
  end
  return hl.dsp.exec_cmd(command)
end

local restart = quote(root .. "/scripts/restart-shell.sh") .. " --root " .. quote(root)

-- { mods, key, kind, arg, desc, flags }
local binds = {
  { "SUPER", "mouse:272", "dispatcher", hl.dsp.window.drag(), "Drag window", { mouse = true } },
  { "SUPER", "mouse:273", "dispatcher", hl.dsp.window.resize(), "Resize window with the mouse", { mouse = true } },
  { "SUPER", "Q", "dispatcher", hl.dsp.window.close(), "Close window" },
  { "SUPER", "F", "app", "browser", "Open browser" },
  { "SUPER", "E", "app", "fileManager", "Open file manager" },
  { "SUPER", "RETURN", "app", "terminal", "Open terminal" },
  { "SUPER", "R", "exec", restart, "Restart the shell" },
  { "SHIFT + SUPER", "F", "dispatcher", hl.dsp.window.float({ action = "toggle" }), "Toggle floating window" },
  { "SHIFT + SUPER", "RETURN", "dispatcher",
    hl.dsp.window.fullscreen({ mode = "fullscreen", action = "toggle" }), "Toggle fullscreen" },
  { "SUPER", "mouse_down", "dispatcher", hl.dsp.focus({ workspace = "m+1" }), "Next workspace" },
  { "SUPER", "mouse_up", "dispatcher", hl.dsp.focus({ workspace = "m-1" }), "Previous workspace" },
  { "SUPER", "L", "global", "lock", "Lock the screen", { locked = true } },
  { "", "XF86PowerOff", "global", "lock", "Lock the screen with the power button", { locked = true } },
  { "SUPER", "SPACE", "ipc", { "media", "playPause" }, "Play or pause media", { locked = true } },
  { "", "XF86AudioPause", "ipc", { "media", "pause" }, "Pause media", { locked = true } },
  { "", "XF86AudioPlay", "ipc", { "media", "play" }, "Play media", { locked = true } },
  { "", "XF86AudioPrev", "ipc", { "media", "previous" }, "Previous track", { locked = true } },
  { "", "XF86AudioNext", "ipc", { "media", "next" }, "Next track", { locked = true } },
  { "SUPER", "C", "global", "clipboard", "Open clipboard history" },
  { "SUPER", "D", "global", "launcher", "Open launcher" },
  { "SUPER", "M", "global", "media", "Open media popup" },
  { "SUPER", "B", "global", "controlcenter", "Open control center" },
  { "SUPER", "W", "global", "wallpaper", "Open wallpaper picker" },
  { "SUPER", "S", "global", "clock", "Open clock and calendar" },
  { "SUPER", "N", "global", "network", "Open Wi-Fi networks" },
  { "SUPER", "V", "global", "audio", "Open audio controls" },
  { "SUPER", "H", "global", "guide", "Show keybind guide" },
  { "SUPER", "A", "global", "barautohide", "Toggle bar auto-hide" },
  { "SHIFT + SUPER", "S", "global", "shotarea", "Screenshot an area", { locked = true } },
  { "SHIFT + SUPER", "C", "global", "shotareaedit", "Screenshot an area and edit", { locked = true } },
  { "SHIFT + SUPER", "G", "global", "shotfulledit", "Screenshot the screen and edit", { locked = true } },
  { "", "Print", "global", "shotfull", "Screenshot the screen", { locked = true } },
  { "SHIFT + SUPER", "R", "global", "recfull", "Record the screen", { locked = true } },
  { "SHIFT + SUPER", "T", "global", "recarea", "Record an area", { locked = true } },
  { "SHIFT + SUPER", "X", "global", "recstop", "Stop recording", { locked = true } },
  { "", "XF86MonBrightnessDown", "ipc", { "brightness", -5 }, "Lower brightness", { locked = true, repeating = true } },
  { "", "XF86MonBrightnessUp", "ipc", { "brightness", 5 }, "Raise brightness", { locked = true, repeating = true } },
  { "", "XF86AudioMicMute", "exec", "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle", "Toggle microphone mute", { locked = true } },
  { "", "XF86AudioMute", "exec", "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle", "Toggle sound mute", { locked = true } },
  { "", "XF86AudioLowerVolume", "exec", "wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%-", "Lower volume", { locked = true, repeating = true } },
  { "", "XF86AudioRaiseVolume", "exec", "wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+", "Raise volume", { locked = true, repeating = true } },
  { "SUPER", "TAB", "global", "overview", "Show workspace overview" },
  { "SUPER", "ESCAPE", "global", "powermenu", "Open power menu" },
  { "SHIFT + SUPER", "N", "global", "notifications", "Open notification center" },
  { "SUPER", "COMMA", "global", "settings", "Open settings" },
}

local directions = {
  { key = "Left", name = "left", x = -50, y = 0, resize = "Make window narrower" },
  { key = "Right", name = "right", x = 50, y = 0, resize = "Make window wider" },
  { key = "Up", name = "up", x = 0, y = -50, resize = "Make window shorter" },
  { key = "Down", name = "down", x = 0, y = 50, resize = "Make window taller" },
}

for _, d in ipairs(directions) do
  binds[#binds + 1] = { "SUPER", d.key, "dispatcher",
    hl.dsp.focus({ direction = d.name }), "Focus window " .. d.name }
  binds[#binds + 1] = { "CTRL + SUPER", d.key, "dispatcher",
    hl.dsp.window.move({ direction = d.name }), "Move window " .. d.name }
  binds[#binds + 1] = { "SHIFT + SUPER", d.key, "dispatcher",
    hl.dsp.window.resize({ x = d.x, y = d.y, relative = true }), d.resize, { repeating = true } }
end

for n = 1, 10 do
  local key = tostring(n % 10)
  binds[#binds + 1] = { "SUPER", key, "dispatcher",
    hl.dsp.focus({ workspace = n }), "Switch to workspace " .. n }
  binds[#binds + 1] = { "SHIFT + SUPER", key, "dispatcher",
    hl.dsp.window.move({ workspace = n }), "Move window to workspace " .. n }
end

local function app_action(name)
  local apps = config.apps
  local command = type(apps) == "table" and apps[name]
  if type(command) == "string" and command:find("%S") then
    return hl.dsp.exec_cmd(command)
  end
  return function() end
end

-- Fallback calls for popups and the lock; other globals have none.
local fallback = { lock = { "lock" } }
for _, name in ipairs({ "clipboard", "launcher", "media", "controlcenter", "wallpaper", "clock",
  "guide", "overview", "powermenu", "notifications", "settings" }) do
  fallback[name] = { "toggle", name }
end

local actions = {
  dispatcher = function(action)
    return action
  end,
  global = function(name)
    if USE_IPC_FALLBACK and fallback[name] then
      return exec_cmd(table.unpack(fallback[name]))
    end
    return hl.dsp.global("hyprqs:" .. name)
  end,
  ipc = function(args)
    return exec_cmd(table.unpack(args))
  end,
  app = app_action,
  exec = function(command)
    return hl.dsp.exec_cmd(command)
  end,
}

for _, entry in ipairs(binds) do
  local mods, key, kind, arg, desc, flags = table.unpack(entry, 1, 6)
  local options = { description = desc }
  for name, value in pairs(flags or {}) do
    options[name] = value
  end
  local combo = mods == "" and key or mods .. " + " .. key
  hl.bind(combo, actions[kind](arg), options)
end
