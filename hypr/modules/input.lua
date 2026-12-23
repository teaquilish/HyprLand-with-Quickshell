local config = require("lib.config")

local keys = {
  kbLayout = "kb_layout",
  kbVariant = "kb_variant",
  kbOptions = "kb_options",
  followMouse = "follow_mouse",
  sensitivity = "sensitivity",
  repeatRate = "repeat_rate",
  repeatDelay = "repeat_delay",
}

local input = {
  touchpad = { natural_scroll = true, tap_to_click = true },
}

local source = config.input
if type(source) == "table" then
  -- Empty values are left out so the Hyprland default applies.
  for name, key in pairs(keys) do
    local value = source[name]
    if value ~= "" then
      input[key] = value
    end
  end
else
  print("hyprqs: ignoring input: not an object")
end

hl.config({ input = input })
