local config = require("lib.config")

-- look.lua already warns when look is not an object.
local look = config.look
local glass = type(look) == "table" and tonumber(look.glass) or 0

-- The rules are static: changing glass between 0 and above 0 needs "hyprctl reload".
if glass > 0 then
  for _, name in ipairs({ "bar", "popup", "osd", "notif", "overview" }) do
    hl.layer_rule({
      match = { namespace = "^hyprqs-" .. name .. "$" },
      blur = true,
      ignore_alpha = 0.3,
    })
  end
end
