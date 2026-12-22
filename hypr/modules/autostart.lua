local root = require("lib.config").root

local function quote(text)
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

hl.on("hyprland.start", function()
  local runtime = os.getenv("XDG_RUNTIME_DIR")
  if not runtime or runtime == "" then
    print("hyprqs: XDG_RUNTIME_DIR is not set, autostart skipped")
    return
  end
  local signature = os.getenv("HYPRLAND_INSTANCE_SIGNATURE")
  if not signature or signature == "" then
    signature = "default"
  end
  local dir = runtime .. "/hyprqs/" .. signature
  local marker = dir .. "/autostart-done"
  local done = io.open(marker, "r")
  if done then
    done:close()
    return
  end

  local nested = os.getenv("HYPRQS_NESTED") == "1"
  local probe = "mkdir -p " .. quote(dir)
  if not nested then
    probe = probe .. "; command -v wl-paste >/dev/null && command -v cliphist >/dev/null && echo watch"
  end
  -- Decide on the printed token only: exit statuses are unreliable inside Hyprland.
  local watch = false
  local pipe = io.popen("{ " .. probe .. "; } 2>/dev/null")
  if pipe then
    watch = (pipe:read("a") or ""):find("watch", 1, true) ~= nil
    pipe:close()
  end

  local command = quote(root .. "/scripts/run-shell.sh") .. " --root " .. quote(root)
  if os.getenv("HYPRQS_DEV") == "1" then
    command = command .. " --dev"
  end
  hl.exec_cmd(command)
  if watch then
    hl.exec_cmd("wl-paste --type text --watch cliphist store")
    hl.exec_cmd("wl-paste --type image --watch cliphist store")
  end

  local file = io.open(marker, "w")
  if file then
    file:close()
  else
    print("hyprqs: cannot create the autostart marker")
  end
end)
