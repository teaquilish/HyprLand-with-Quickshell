-- The default mode is "preferred": "highrr" ranks refresh rate first and can leave
-- the native resolution. To opt in per output, set it in config.json, for example
-- "monitors": { "FAKE-1": { "mode": "highrr" } }
local config = require("lib.config")

local defaults = { mode = "preferred", position = "auto", scale = "auto" }

local function warn(reason)
  print((("hyprqs: " .. reason):gsub("[\r\n]+", " ")))
end

local function add(output, entry)
  local monitor = { output = output, transform = entry.transform }
  for field, value in pairs(defaults) do
    if entry[field] == nil then
      monitor[field] = value
    else
      monitor[field] = entry[field]
    end
  end
  hl.monitor(monitor)
end

add("", {})

local monitors = config.monitors
if monitors == nil then
  return
end
if type(monitors) ~= "table" then
  warn("ignoring monitors: not an object")
  return
end

local function is_object(value)
  if type(value) ~= "table" then
    return false
  end
  for key in pairs(value) do
    if type(key) ~= "string" then
      return false
    end
  end
  return true
end

local names = {}
for name, entry in pairs(monitors) do
  if type(name) == "string" and is_object(entry) then
    names[#names + 1] = name
  else
    warn("ignoring monitors entry " .. tostring(name))
  end
end
table.sort(names)

for _, name in ipairs(names) do
  add(name, monitors[name])
end
