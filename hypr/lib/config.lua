local json = require("lib.json")

local ENOENT = 2

local root = HYPRQS_ROOT
if root == nil then
  error("hyprqs: HYPRQS_ROOT is not set (the install stub sets it before loading the config)", 0)
end

local home_warned = false

local function xdg_config()
  local dir = os.getenv("XDG_CONFIG_HOME")
  if dir and dir ~= "" then
    return dir
  end
  local home = os.getenv("HOME")
  if home and home ~= "" then
    return home .. "/.config"
  end
  if not home_warned then
    home_warned = true
    print("hyprqs: HOME not set")
  end
  return nil
end

-- Returns the text, or nil, reason, errno. Reading can fail after a successful open (directory).
local function read_file(path)
  local file, reason, code = io.open(path, "rb")
  if not file then
    return nil, reason, code
  end
  local text, read_reason, read_code = file:read("a")
  file:close()
  return text, read_reason, read_code
end

-- The decoder is lenient (trailing commas, 01, 0x10, 1.), so check the text it accepted.
local function strict_error(text)
  local bare = text:gsub("\\.", ""):gsub('"[^"]*"', '""')
  if bare:find(",[ \t\r\n]*[%]}]") then
    return "trailing comma"
  end
  for token in bare:gmatch('[^ \t\r\n,:{}%[%]"]+') do
    if token ~= "true" and token ~= "false" and token ~= "null" then
      local int = token:gsub("[eE][+-]?%d+$", ""):gsub("%.%d+$", "")
      if not (int == "0" or int == "-0" or int:find("^%-?[1-9]%d*$")) then
        return "invalid number '" .. token .. "'"
      end
    end
  end
end

-- The decoder gives the same table for {} and [], so every array gets a first element:
-- then only objects lack [1]. unmark() removes it again.
local function mark_arrays(text)
  local in_string = false
  return (text:gsub('\\?[\\"%[]', function(found)
    if found == '"' then
      in_string = not in_string
    elseif found == "[" and not in_string then
      return "[true,"
    end
  end))
end

-- Accepts only a strict JSON object; the result has its arrays marked.
local function decode_object(text)
  local ok, result = pcall(json.decode, text)
  if not ok then
    return nil, (tostring(result):gsub("^.-:%d+: ", "")) -- drop the source position of the decoder
  end
  local reason = strict_error(text)
  if reason then
    return nil, reason
  end
  if not text:match("^[ \t\r\n]*{") then
    return nil, "not a JSON object"
  end
  ok, result = pcall(json.decode, mark_arrays(text))
  if not ok then
    return nil, (tostring(result):gsub("^.-:%d+: ", ""))
  end
  return result
end

local function is_object(value)
  return type(value) == "table" and value[1] == nil
end

-- Both sides are marked. Only object over object merges; every other pair replaces.
local function merge(base, over)
  for key, value in pairs(over) do
    if is_object(base[key]) and is_object(value) then
      merge(base[key], value)
    else
      base[key] = value
    end
  end
end

-- Nulls leave holes in arrays, so shift by the real keys instead of the length.
local function unmark(value)
  local is_array = not is_object(value)
  local keys = {}
  for key in pairs(value) do
    keys[#keys + 1] = key
  end
  if is_array then
    table.sort(keys)
  end
  for _, key in ipairs(keys) do
    local child = value[key]
    if type(child) == "table" then
      unmark(child)
    end
    if is_array then
      value[key] = nil
      if key > 1 then
        value[key - 1] = child
      end
    end
  end
end

local function warn(path, reason)
  local line = "hyprqs: ignoring " .. path .. ": " .. tostring(reason)
  print((line:gsub("[\r\n]+", " ")))
end

local function load_defaults()
  local path = root .. "/config/defaults.json"
  local text, reason = read_file(path)
  local result
  if text then
    result, reason = decode_object(text)
  end
  if not result then
    error("hyprqs: cannot load " .. path .. ": " .. tostring(reason), 0)
  end
  return result
end

local function load_user()
  local base = xdg_config()
  if not base then
    return nil
  end
  local path = base .. "/hyprqs/config.json"
  local text, reason, code = read_file(path)
  local result
  if text then
    result, reason = decode_object(text)
  elseif code == ENOENT then
    return nil
  end
  if not result then
    warn(path, reason)
  end
  return result, path
end

local config = load_defaults()
local user, user_path = load_user()
if user then
  local ok, reason = pcall(function()
    merge(config, user)
    unmark(config)
  end)
  if not ok then
    warn(user_path, (tostring(reason):gsub("^.-:%d+: ", "")))
    config = load_defaults() -- the merge may be half done
    unmark(config)
  end
else
  unmark(config)
end

-- Set after the merge so the user file cannot replace them.
config.xdg_config = xdg_config
config.root = root

return config
