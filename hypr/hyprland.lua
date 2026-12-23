local ENOENT = 2

if HYPRQS_ROOT == nil then
  local dir = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
  HYPRQS_ROOT = dir == "." and ".." or dir:match("^(.*)/[^/]*$") or "."
end
package.path = HYPRQS_ROOT .. "/hypr/?.lua;" .. HYPRQS_ROOT .. "/hypr/modules/?.lua"

local function report(what, reason)
  -- No tostring() on other types: a __tostring could raise.
  if type(reason) ~= "string" and type(reason) ~= "number" then
    reason = "error of type " .. type(reason)
  end
  local line = "hyprqs: " .. what .. ": " .. reason
  print((line:gsub("[\r\n]+", " ")))
end

local xdg_config
for _, name in ipairs({
  "lib.config", "env", "gpu", "monitors", "input", "look",
  "animations", "rules", "layers", "binds", "autostart",
}) do
  local ok, result = pcall(require, name)
  if not ok then
    report("module " .. name .. " failed", result)
  elseif name == "lib.config" and type(result) == "table" then
    -- Hyprland's require reports errors itself, so success can still give no function.
    xdg_config = result.xdg_config
  end
end

-- User override, last so that it wins.
local base
if xdg_config then
  base = xdg_config()
else
  base = os.getenv("XDG_CONFIG_HOME")
  if not base or base == "" then
    local home = os.getenv("HOME")
    base = home and home ~= "" and home .. "/.config" or nil
  end
end
if base then
  local path = base .. "/hyprqs/hyprland.lua"
  local file, reason, code = io.open(path, "rb")
  if file then
    file:close()
    local ok, err = pcall(dofile, path)
    if not ok then
      report("cannot load " .. path, err)
    end
  elseif code ~= ENOENT then
    report("cannot load " .. path, reason)
  end
end
