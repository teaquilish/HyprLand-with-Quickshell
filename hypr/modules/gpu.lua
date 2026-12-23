-- Loads the GPU settings file that the install script generates, if there is one.
local config = require("lib.config")

local ENOENT = 2

local base = config.xdg_config()
if not base then
  return
end
local path = base .. "/hyprqs/generated/gpu.lua"

local function warn(reason)
  -- No tostring() on other types: a __tostring of the generated file could raise.
  if type(reason) ~= "string" and type(reason) ~= "number" then
    reason = "error of type " .. type(reason)
  end
  local line = "hyprqs: cannot load " .. path .. ": " .. reason
  print((line:gsub("[\r\n]+", " ")))
end

local file, reason, code = io.open(path, "rb")
if not file then
  if code ~= ENOENT then
    warn(reason)
  end
  return
end
file:close()

local ok, err = pcall(dofile, path)
if not ok then
  warn(err)
end
