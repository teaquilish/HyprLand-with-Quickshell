local config = require("lib.config")

-- The shell uses the same preset names and colours.
local presets = {
  blue = "#8AB4FF",
  violet = "#B69CFF",
  cyan = "#6FE3E1",
  mint = "#7EE0A8",
  amber = "#FFC46B",
  rose = "#FF8FA3",
}

local function warn(reason)
  print((("hyprqs: " .. reason):gsub("[\r\n]+", " ")))
end

local function rgba(hex, alpha)
  return string.format("rgba(%s%02x)", hex:sub(2), math.floor(alpha * 255 + 0.5))
end

local look = config.look
local accent = presets.blue
local glass = 0

if type(look) == "table" then
  local value = look.accent
  if type(value) == "string" and presets[value] then
    accent = presets[value]
  elseif type(value) == "string" and value:match("^#%x%x%x%x%x%x$") then
    accent = value
  else
    warn("invalid look.accent " .. tostring(value) .. ", using blue")
  end
  glass = tonumber(look.glass) or 0
else
  warn("ignoring look: not an object")
end

hl.config({
  general = {
    gaps_in = 5,
    gaps_out = 10,
    border_size = 2,
    col = {
      active_border = { colors = { rgba(accent, 1), rgba(accent, 0.55) }, angle = 45 },
      inactive_border = rgba("#ffffff", 0.06),
    },
  },
  decoration = {
    rounding = 14,
    rounding_power = 2.0,
    active_opacity = 1.0,
    inactive_opacity = 1.0,
    dim_inactive = false,
    shadow = {
      enabled = true,
      range = 20,
      render_power = 3,
      color = rgba("#000000", 0.35),
      offset = { 0, 4 },
    },
    blur = {
      -- Blur in layer rules needs this switch on; no window blur rules are added.
      enabled = glass > 0,
      size = 6,
      passes = 2,
      noise = 0.015,
      contrast = 1.0,
      brightness = 0.9,
      vibrancy = 0.17,
      new_optimizations = true,
      xray = false,
      popups = false,
      special = false,
    },
  },
  misc = {
    disable_hyprland_logo = true,
    allow_session_lock_restore = true,
  },
  debug = {
    vfr = true,
  },
})
