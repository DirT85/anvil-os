# Anvil OS

A lean Arch Linux dual-boot setup for running [Anvil](https://github.com/DirT85/anvil) on a Windows laptop.
It boots to a terminal (about 300 MB of RAM in use). `gui` starts Hyprland when you need a browser, video or VM windows.
Leaving the desktop with SUPER+SHIFT+ESC frees that memory again.

## Install

In PowerShell on the Windows laptop:

```powershell
irm https://raw.githubusercontent.com/DirT85/anvil-os/master/install.ps1 | iex
```

What the command does:

1. **Windows side.** It checks the PC, then shrinks C: by 152 GB: a 2 GB installer partition (`ANVILBOOT`) plus 150 GB of free space for Linux.
   It copies the official Arch ISO (checksum verified) onto `ANVILBOOT` and sets a one-time boot into it.
   If Secure Boot is on, or the page file blocks the shrink, it restarts once first. Paste the command again afterwards.
2. **Installer.** It joins the same Wi-Fi Windows was on, asks you to type `yes`, and installs into the free space only.
   It adds a GRUB menu (Anvil OS / Windows / rescue) and asks you for a password.
3. **Updates.** `sudo anvil-os-update` pulls new commands, desktop config and fixes from this repo.
4. **First login.** Run `anvil-setup`. It joins Tailscale, copies your SSH key, Anvil settings and models from Windows,
   and installs Node 22, Anvil and LM Studio's headless engine. It also adds the `anvil` and `anvil-desktop` commands.

Settings: `$env:ANVIL_LINUX_GB = 100` before running sets the size; `$env:ANVIL_YES = 1` skips the confirmation prompts.

## What's included

| | |
|---|---|
| Terminal | bash, tmux, neovim, `impala` (Wi-Fi), `bluetui`, `wiremix` (audio), `btop` |
| Desktop (`gui`) | Hyprland, waybar, foot, rofi, mako, Chromium, mpv. Draws on the iGPU; `gui --external` adds the NVIDIA outputs |
| Sandboxes | `sandbox [image] [cmd]` (throwaway podman container with the current folder mounted), distrobox |
| VMs | QEMU/KVM + libvirt (socket-activated, no RAM until used), virt-manager (SUPER+SHIFT+V) |
| Memory | zram swap (zstd, half of RAM), journal capped at 200 MB, no NetworkManager (iwd + networkd) |
| ASUS (G14) | `fan` for profiles and custom curves, Fn+F5 cycles profiles, Fn+F2/F3 keyboard light, ROG key opens rog-control-center (in `gui`) |
| Disk | If Windows can't shrink C: far enough (stuck `$MFT`), the installer shrinks it with `ntfsresize` after a dry run |
| NVIDIA | `nvidia-open`, powered down when idle (RTD3); `prime-run <app>` to use it |

## Keys (in `gui`)

SUPER+Return terminal, SUPER+Space menu (apps, Wi-Fi, Bluetooth, audio, fans, power), SUPER+Alt+Space apps, SUPER+Shift+B browser, SUPER+A Anvil, SUPER+W close,
SUPER+1-9 workspaces, SUPER+F fullscreen, SUPER+T float, Print region screenshot, SUPER+Shift+Esc back to the terminal.

## Undo

In Windows: delete the `ANVILBOOT` and Linux partitions in Disk Management, extend C:, then run
`bcdedit /enum firmware` and delete the "AnvilOS" entry with `bcdedit /delete {id}`.
