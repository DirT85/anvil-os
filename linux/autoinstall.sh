#!/usr/bin/env bash
# Anvil OS - live-ISO stage. The "Anvil OS installer" boot entry runs this on tty1.
# Touches only: the largest free block on the disk that holds ANVILBOOT (creates the Linux
# root there), plus a small GRUB folder on the existing EFI partition. Windows is not modified.
set -Eeuo pipefail

SRC=/run/archiso/bootmnt/anvil-os
WORK=/root/anvil-os
LOG=/root/anvil-install.log
exec > >(tee -a "$LOG") 2>&1

say()  { printf '\n\e[1;36m==> %s\e[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\e[1;33m    %s\e[0m\n' "$*"; }
die()  { printf '\n\e[1;31m!! %s\e[0m\n' "$*"; exit 1; }
trap 'printf "\n\e[1;31m!! Failed at line %s (log: %s). Type reboot to go back to Windows.\e[0m\n" "$LINENO" "$LOG"' ERR

rm -rf "$WORK"; cp -r "$SRC" "$WORK"
[[ -z $(tail -c1 "$WORK/config.env") ]] || echo >> "$WORK/config.env"   # appended lines must start fresh
# shellcheck disable=SC1091
source "$WORK/config.env"
ANVIL_USER=${ANVIL_USER:-anvil}
ANVIL_HOSTNAME=${ANVIL_HOSTNAME:-anvil-laptop}
ANVIL_MIN_GB=${ANVIL_MIN_GB:-40}

clear
printf '\e[1;36m  Anvil OS installer\e[0m\n  Log: %s\n' "$LOG"

# SSH keys from Windows let the desktop watch/help over the LAN while this runs.
if [[ -s $WORK/authorized_keys ]]; then
  install -dm700 /root/.ssh && install -m600 "$WORK/authorized_keys" /root/.ssh/authorized_keys
fi

# --- Network ------------------------------------------------------------------
say 'Getting online'
online() { curl -fsI --max-time 6 https://geo.mirror.pkgbuild.com/ >/dev/null 2>&1; }
if ! online && [[ -s $WORK/wifi.txt ]]; then
  { IFS= read -r SSID; IFS= read -r PSK; } < "$WORK/wifi.txt"
  rfkill unblock all || true
  dev=""
  for _ in $(seq 20); do dev=$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}'); [[ -n $dev ]] && break; sleep 1; done
  if [[ -n $dev ]]; then
    info "Wi-Fi: joining '$SSID' on $dev"
    for _ in $(seq 10); do
      iwctl station "$dev" scan >/dev/null 2>&1 || true; sleep 3
      iwctl --passphrase "$PSK" station "$dev" connect "$SSID" >/dev/null 2>&1 && break
    done
  fi
fi
for _ in $(seq 30); do online && break; sleep 2; done
while ! online; do
  warn 'No internet. Run:  iwctl station wlan0 connect "<network name>"   then type exit.'
  bash || true
done
info 'Online.'
ip4=$(ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -1)
[[ -s /root/.ssh/authorized_keys ]] && info "Desktop can follow along: ssh root@$ip4 tail -f $LOG"
timedatectl set-ntp true || true
systemctl start pacman-init.service || true
sed -i '1i Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch' /etc/pacman.d/mirrorlist
sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 8/' /etc/pacman.conf

# --- Disk ---------------------------------------------------------------------
say 'Finding the disk'
STAGE=$(blkid -L ANVILBOOT) || die 'ANVILBOOT partition not found.'
DISK=/dev/$(lsblk -no PKNAME "$STAGE")
ESP=$(lsblk -lnpo NAME,PARTTYPE "$DISK" | awk 'tolower($2)=="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"{print $1; exit}')
[[ -n $ESP ]] || die "No EFI system partition on $DISK."
SS=$(blockdev --getss "$DISK")
ROOT=$(lsblk -lnpo NAME,PARTLABEL "$DISK" | awk '$2=="anvilroot"{print $1; exit}')
WIN=""

lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTLABEL "$DISK"
echo
if [[ -n $ROOT ]]; then
  info "Found the Anvil OS root from an earlier attempt: $ROOT (it will be reformatted)."
else
  FREE_SECTORS=$(sfdisk -F "$DISK" | awk '$1 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ { if ($3 > m) m = $3 } END { print m + 0 }')
  FREE_GB=$(( FREE_SECTORS * SS / 1024 / 1024 / 1024 ))
  NTFS_GB=${ANVIL_NTFS_SHRINK_GB:-0}
  if (( FREE_GB < ANVIL_MIN_GB && NTFS_GB > 0 )); then
    # Windows couldn't free the space itself; shrink C: from here.
    # shellcheck disable=SC1091
    source "$WORK/shrink-windows.sh"
    WIN=$(find_windows_part "$DISK" "$STAGE") || die 'Could not find (or safely mount) the Windows partition before ANVILBOOT. Boot Windows, shut it down normally, and try again.'
    say "Dry run: shrinking Windows ($WIN) by ${NTFS_GB} GB"
    windows_shrink_check "$WIN" "$NTFS_GB" || die 'ntfsresize says it cannot shrink Windows that far. Nothing was changed.'
    info "Will shrink Windows ($WIN) by ${NTFS_GB} GB (dry run passed), then create a Linux partition there."
    warn 'Windows runs a quick disk check the first time it starts afterwards; let it finish.'
  else
    (( FREE_GB >= ANVIL_MIN_GB )) || die "Largest free space on $DISK is ${FREE_GB} GB (need ${ANVIL_MIN_GB})."
    info "Will create a ${FREE_GB} GB Linux partition in the free space on $DISK."
  fi
fi
info "EFI partition (shared with Windows; only a GRUB folder is added): $ESP"
if [[ ${ANVIL_YES:-0} != 1 ]]; then
  read -rp $'\n    Type yes to install: ' ans
  [[ $ans == yes ]] || die 'Stopped. Nothing was changed.'
fi

if [[ -n ${WIN:-} ]]; then
  say "Shrinking Windows by ${NTFS_GB} GB (10-30 minutes; keep it plugged in)"
  windows_shrink "$WIN" "$DISK" "$NTFS_GB" || die 'Shrinking Windows failed (see above).'
fi
if [[ -z $ROOT ]]; then
  command -v sgdisk >/dev/null || pacman -Sy --noconfirm --needed gptfdisk >/dev/null
  # 0:0:0 = start and end of the largest free block.
  sgdisk -n 0:0:0 -t 0:8304 -c 0:anvilroot "$DISK"
  partprobe "$DISK" || true; udevadm settle
  ROOT=$(lsblk -lnpo NAME,PARTLABEL "$DISK" | awk '$2=="anvilroot"{print $1; exit}')
fi
[[ -b $ROOT ]] || die 'Could not find the new partition.'

say "Formatting $ROOT"
umount -R /mnt 2>/dev/null || true
mkfs.ext4 -F -L anvilroot "$ROOT"
mount "$ROOT" /mnt
mount --mkdir "$ESP" /mnt/efi
(( $(df --output=avail -m /mnt/efi | tail -1) >= 4 )) || die 'EFI partition is full (need 4 MB for GRUB).'

# --- Packages -----------------------------------------------------------------
UCODE=intel-ucode; grep -q AuthenticAMD /proc/cpuinfo && UCODE=amd-ucode
PKGS=(
  base base-devel linux linux-headers linux-firmware "$UCODE" sof-firmware
  grub efibootmgr sudo man-db bash-completion terminus-font
  iwd impala openssh bluez bluez-utils bluetui power-profiles-daemon asusctl acpid
  zram-generator git github-cli tmux neovim ripgrep fd fzf jq btop unzip wget rsync lsof pciutils
  ntfs-3g dosfstools mise tailscale
  # audio
  pipewire pipewire-pulse pipewire-alsa wireplumber wiremix
  # desktop (only runs after `gui`)
  rog-control-center hyprland xdg-desktop-portal-hyprland xdg-desktop-portal-gtk hyprpolkitagent qt5-wayland qt6-wayland
  waybar rofi libnotify mako foot grim slurp wl-clipboard brightnessctl playerctl
  ttf-jetbrains-mono-nerd noto-fonts noto-fonts-emoji
  chromium mpv yt-dlp imv
  # sandboxes and VMs
  podman podman-compose distrobox qemu-desktop libvirt virt-manager virt-viewer dnsmasq edk2-ovmf swtpm
)
if lspci -n | grep -qE ' 03(00|02): 10de:'; then
  PKGS+=(nvidia-open nvidia-utils nvidia-prime)
  echo 'ANVIL_NVIDIA=1' >> "$WORK/config.env"
fi

say 'Installing packages (10-20 minutes)'
pacstrap -K /mnt "${PKGS[@]}"
genfstab -U /mnt >> /mnt/etc/fstab

# --- Configure (in the new system) ---------------------------------------------
say 'Configuring'
echo "ANVIL_ESP_UUID=$(blkid -s UUID -o value "$ESP")" >> "$WORK/config.env"
rm -rf /mnt/root/anvil-os; cp -r "$WORK" /mnt/root/anvil-os
rm -f /mnt/root/anvil-os/wifi.txt
arch-chroot /mnt /bin/bash /root/anvil-os/chroot-setup.sh

# Wi-Fi for the installed system (iwd names the file after the SSID, hex-encoded if unusual).
if [[ -s $WORK/wifi.txt ]]; then
  { IFS= read -r SSID; IFS= read -r PSK; } < "$WORK/wifi.txt"
  if [[ $SSID =~ ^[A-Za-z0-9_-]+$ ]]; then f=$SSID; else f="=$(printf %s "$SSID" | od -An -tx1 | tr -d ' \n')"; fi
  install -dm700 /mnt/var/lib/iwd
  printf '[Security]\nPassphrase=%s\n' "$PSK" > "/mnt/var/lib/iwd/$f.psk"
  chmod 600 "/mnt/var/lib/iwd/$f.psk"
fi
# arch-chroot bind-mounts resolv.conf, so this link has to be made from out here.
ln -sf ../run/systemd/resolve/stub-resolv.conf /mnt/etc/resolv.conf

say "Choose a password for $ANVIL_USER (also used for sudo)"
until arch-chroot /mnt passwd "$ANVIL_USER"; do warn 'Try again.'; done

# --- Turn ANVILBOOT into a rescue system and remove the Wi-Fi password from it ---
say 'Finishing'
if mount -o remount,rw /run/archiso/bootmnt 2>/dev/null; then
  rm -f /run/archiso/bootmnt/anvil-os/wifi.txt
  rescue=$(tr -d '\r\n' < "$WORK/rescue-entry.txt" 2>/dev/null || true)
  [[ -n $rescue ]] && printf 'default %s\ntimeout 5\n' "$rescue" > /run/archiso/bootmnt/loader/loader.conf
  sync; mount -o remount,ro /run/archiso/bootmnt || true
fi
cp "$LOG" /mnt/var/log/anvil-install.log || true
sync; umount -R /mnt

printf '\n\e[1;32m==> Done.\e[0m\n'
info 'The boot menu now lists Anvil OS (default), Windows, and a rescue system.'
info "Log in as $ANVIL_USER, then run:  anvil-setup"
read -rp $'\n    Press Enter to reboot.' _
reboot
