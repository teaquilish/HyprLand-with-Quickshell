local config = require("lib.config")

-- look.lua already warns when look is not an object.
local look = config.look
local motion = not (type(look) == "table" and look.reducedMotion == true)

-- Curves must exist before the leaves that name them.
local function curve(name, x0, y0, x1, y1)
  hl.curve(name, { type = "bezier", points = { { x0, y0 }, { x1, y1 } } })
end

curve("hqDecel", 0.05, 0.7, 0.1, 1.0)
curve("hqStd", 0.2, 0.0, 0.0, 1.0)
curve("hqAccel", 0.3, 0.0, 0.8, 0.15)
curve("hqSpring", 0.34, 1.56, 0.64, 1.0) -- reserved, no leaf uses it yet

local function animate(leaf, enabled, speed, bezier, style)
  if enabled then
    hl.animation({ leaf = leaf, enabled = true, speed = speed, bezier = bezier, style = style })
  else
    hl.animation({ leaf = leaf, enabled = false })
  end
end

animate("windowsIn", motion, 3.0, "hqDecel", "popin 92%")
animate("windowsOut", motion, 2.0, "hqAccel", "popin 92%")
animate("windowsMove", motion, 3.0, "hqStd", "slide")
animate("fadeIn", true, 2.0, "hqDecel")
animate("fadeOut", true, 1.6, "hqAccel")
animate("border", true, 4.0, "hqStd")
animate("workspaces", motion, 3.5, "hqDecel", "slide")
animate("specialWorkspace", true, 3.0, "hqDecel", "slidevert")

-- The shell animates its own surfaces. The fade leaves do not inherit from layers.
animate("layersIn", false)
animate("layersOut", false)
animate("fadeLayersIn", false)
animate("fadeLayersOut", false)
