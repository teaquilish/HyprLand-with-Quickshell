-- Non-GPU variables only. Hyprland itself sets XDG_SESSION_TYPE always
-- and XDG_CURRENT_DESKTOP when it is unset.
hl.env("XCURSOR_SIZE", "24")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("XDG_SESSION_DESKTOP", "Hyprland")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
