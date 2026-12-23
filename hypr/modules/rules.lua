-- An empty match never matches, so both all-window rules match every class instead.
hl.window_rule({
  name = "hyprqs-suppress-maximize",
  match = { class = ".*" },
  suppress_event = "maximize",
})
-- See-through windows stay unblurred; layer blur is not affected.
hl.window_rule({
  name = "hyprqs-no-blur",
  match = { class = ".*" },
  no_blur = true,
})

hl.window_rule({
  name = "hyprqs-picture-in-picture",
  match = { title = "^Picture-in-Picture$" },
  float = true,
  pin = true,
  -- Percent strings parse but do not evaluate, so size by monitor expressions.
  size = { "monitor_w*0.25", "monitor_h*0.25" },
})
