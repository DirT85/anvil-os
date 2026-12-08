-- Anvil OS: lean Hyprland. Omarchy-style keys, no shell daemons.
-- SUPER+SHIFT+ESC logs out to the terminal (and frees the RAM).

hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })

hl.env("XCURSOR_SIZE", "24")
hl.env("GDK_BACKEND", "wayland,x11,*")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "wayland")
hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("XDG_SESSION_TYPE", "wayland")
hl.env("XDG_SESSION_DESKTOP", "Hyprland")

hl.config({
  general = {
    gaps_in = 4,
    gaps_out = 8,
    border_size = 2,
    col = {
      active_border = { colors = { "rgba(33ccffee)", "rgba(00ff99ee)" }, angle = 45 },
      inactive_border = "rgba(595959aa)",
    },
    resize_on_border = true,
    layout = "dwindle",
  },
  decoration = {
    rounding = 0,
    shadow = { enabled = false },
    blur = { enabled = false },
  },
  animations = { enabled = false },
  input = {
    kb_layout = "us",
    follow_mouse = 1,
    repeat_rate = 40,
    repeat_delay = 250,
    touchpad = { natural_scroll = false, clickfinger_behavior = true, scroll_factor = 0.4 },
  },
  misc = {
    disable_hyprland_logo = true,
    disable_splash_rendering = true,
    background_color = "rgb(1a1b26)",
    focus_on_activate = true,
  },
  xwayland = { force_zero_scaling = true },
  ecosystem = { no_update_news = true, no_donation_nag = true },
})

hl.on("hyprland.start", function()
  hl.exec_cmd("dbus-update-activation-environment --systemd WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE AQ_DRM_DEVICES")
  hl.exec_cmd("waybar")
  hl.exec_cmd("mako")
  hl.exec_cmd("systemctl --user start hyprpolkitagent")
end)

local function run(cmd) return hl.dsp.exec_cmd(cmd) end

-- Apps
hl.bind("SUPER + RETURN", run("foot"))
hl.bind("SUPER + SPACE", run("anvil-menu"))            -- Omarchy-style menu
hl.bind("SUPER + ALT + SPACE", run("rofi -show drun -show-icons"))  -- straight to apps
hl.bind("SUPER + SHIFT + B", run("chromium"))
hl.bind("SUPER + SHIFT + RETURN", run("chromium"))
hl.bind("SUPER + SHIFT + V", run("virt-manager"))
hl.bind("SUPER + A", run("foot -e anvil"))
hl.bind("SUPER + SHIFT + A", run("foot -e anvil-desktop"))
hl.bind("SUPER + SHIFT + T", run("foot -e btop"))
hl.bind("XF86Launch1", run("rog-control-center"))  -- ROG key: fans, curves, keyboard light

-- Windows
hl.bind("SUPER + W", hl.dsp.window.close())
hl.bind("SUPER + Q", hl.dsp.window.close())
hl.bind("SUPER + T", hl.dsp.window.float({ action = "toggle" }))
hl.bind("SUPER + F", hl.dsp.window.fullscreen({ mode = "fullscreen" }))
hl.bind("SUPER + J", hl.dsp.layout("togglesplit"))
for key, dir in pairs({ LEFT = "l", RIGHT = "r", UP = "u", DOWN = "d" }) do
  hl.bind("SUPER + " .. key, hl.dsp.focus({ direction = dir }))
  hl.bind("SUPER + SHIFT + " .. key, hl.dsp.window.swap({ direction = dir }))
end
hl.bind("SUPER + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })

-- Workspaces
for i = 1, 9 do
  hl.bind("SUPER + " .. i, hl.dsp.focus({ workspace = tostring(i) }))
  hl.bind("SUPER + SHIFT + " .. i, hl.dsp.window.move({ workspace = tostring(i), follow = false }))
end
hl.bind("SUPER + TAB", hl.dsp.focus({ workspace = "m+1" }))
hl.bind("SUPER + SHIFT + TAB", hl.dsp.focus({ workspace = "m-1" }))

-- Screenshots (region to clipboard / full screen to ~/Pictures)
hl.bind("PRINT", run("sh -c 'grim -g \"$(slurp)\" - | wl-copy'"))
hl.bind("SHIFT + PRINT", run("sh -c 'mkdir -p ~/Pictures && grim ~/Pictures/$(date +%F-%H%M%S).png'"))

-- Media keys
hl.bind("XF86AudioRaiseVolume", run("wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+"), { locked = true, repeating = true })
hl.bind("XF86AudioLowerVolume", run("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"), { locked = true, repeating = true })
hl.bind("XF86AudioMute", run("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true })
hl.bind("XF86AudioMicMute", run("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"), { locked = true })
hl.bind("XF86MonBrightnessUp", run("brightnessctl -e4 -n2 set 5%+"), { locked = true, repeating = true })
hl.bind("XF86MonBrightnessDown", run("brightnessctl -e4 -n2 set 5%-"), { locked = true, repeating = true })
hl.bind("XF86AudioPlay", run("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioNext", run("playerctl next"), { locked = true })
hl.bind("XF86AudioPrev", run("playerctl previous"), { locked = true })

-- Leave the desktop
hl.bind("SUPER + SHIFT + ESCAPE", hl.dsp.exit())
