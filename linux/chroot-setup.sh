#!/usr/bin/env bash
# Anvil OS - runs inside the new system (arch-chroot) once, from autoinstall.sh.
set -Eeuo pipefail
# shellcheck disable=SC1091
source /root/anvil-os/config.env
U=$ANVIL_USER
F=/root/anvil-os/files

# --- Basics -------------------------------------------------------------------
if [[ -n ${ANVIL_TIMEZONE:-} && -e /usr/share/zoneinfo/$ANVIL_TIMEZONE ]]; then
  ln -sf "/usr/share/zoneinfo/$ANVIL_TIMEZONE" /etc/localtime
fi
hwclock --systohc
sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen && locale-gen
echo 'LANG=en_US.UTF-8' > /etc/locale.conf
printf 'KEYMAP=us\nFONT=ter-v22b\n' > /etc/vconsole.conf
echo "$ANVIL_HOSTNAME" > /etc/hostname
printf '127.0.0.1 localhost\n::1 localhost\n127.0.1.1 %s\n' "$ANVIL_HOSTNAME" > /etc/hosts

# --- User ---------------------------------------------------------------------
id "$U" &>/dev/null || useradd -m -G wheel,video,input,libvirt -s /bin/bash "$U"
grep -q "^$U:" /etc/subuid || usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$U"
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/10-wheel && chmod 440 /etc/sudoers.d/10-wheel
passwd -l root >/dev/null

# --- Memory: compressed RAM swap instead of a swap file ---------------------------
printf '[zram0]\nzram-size = ram / 2\ncompression-algorithm = zstd\n' > /etc/systemd/zram-generator.conf
cat > /etc/sysctl.d/99-anvil.conf <<'EOF'
# Tuned for zram (https://wiki.archlinux.org/title/Zram#Optimizing_swap_on_zram)
vm.swappiness = 180
vm.watermark_boost_factor = 0
vm.watermark_scale_factor = 125
vm.page-cluster = 0
EOF
# Cap the journal so logs can't grow without bound.
install -Dm644 /dev/stdin /etc/systemd/journald.conf.d/size.conf <<<$'[Journal]\nSystemMaxUse=200M'

# --- Network: iwd + systemd-networkd + resolved (a few MB, no NetworkManager) ------
mkdir -p /etc/iwd
printf '[General]\nEnableNetworkConfiguration=true\n[Network]\nNameResolvingService=systemd\n' > /etc/iwd/main.conf
printf '[Match]\nType=ether\n[Network]\nDHCP=yes\n' > /etc/systemd/network/20-wired.network

# --- SSH (only when keys came over from Windows; keys only, no passwords) ----------
if [[ -s /root/anvil-os/authorized_keys ]]; then
  install -dm700 -o "$U" -g "$U" "/home/$U/.ssh"
  install -m600 -o "$U" -g "$U" /root/anvil-os/authorized_keys "/home/$U/.ssh/authorized_keys"
  printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\nPermitRootLogin no\n' > /etc/ssh/sshd_config.d/10-anvil.conf
  systemctl enable sshd.service
fi

# --- GPU ----------------------------------------------------------------------
# Stable names for the two GPUs, so `gui` can draw on the integrated one and leave NVIDIA asleep.
cat > /etc/udev/rules.d/60-anvil-gpu.rules <<'EOF'
SUBSYSTEM=="drm", KERNEL=="card[0-9]*", DRIVERS=="amdgpu|i915|xe", SYMLINK+="dri/igpu"
SUBSYSTEM=="drm", KERNEL=="card[0-9]*", DRIVERS=="nvidia", SYMLINK+="dri/dgpu"
EOF
if [[ ${ANVIL_NVIDIA:-0} == 1 ]]; then
  # Turing (RTX 20xx) needs runtime power management switched on to power the dGPU down when idle.
  printf 'options nvidia NVreg_DynamicPowerManagement=0x02 NVreg_PreserveVideoMemoryAllocations=1\n' > /etc/modprobe.d/nvidia-anvil.conf
  install -m644 /root/anvil-os/files/80-nvidia-pm.rules /etc/udev/rules.d/80-nvidia-pm.rules
  sed -i -E 's/^(HOOKS=.*) kms /\1 /' /etc/mkinitcpio.conf
  systemctl enable nvidia-suspend.service nvidia-resume.service nvidia-hibernate.service
fi
mkinitcpio -P

# --- Boot menu ----------------------------------------------------------------
sed -i \
  -e 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=5/' \
  -e 's/^GRUB_DEFAULT=.*/GRUB_DEFAULT=saved/' \
  -e 's/^#\?GRUB_SAVEDEFAULT=.*/GRUB_SAVEDEFAULT=true/' \
  -e 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet zswap.enabled=0 nvidia-drm.modeset=1"/' \
  /etc/default/grub
grep -q '^GRUB_SAVEDEFAULT' /etc/default/grub || echo 'GRUB_SAVEDEFAULT=true' >> /etc/default/grub
cat >> /etc/grub.d/40_custom <<EOF

menuentry 'Windows' --class windows {
  insmod part_gpt
  insmod fat
  insmod chain
  search --no-floppy --fs-uuid --set=root $ANVIL_ESP_UUID
  chainloader /EFI/Microsoft/Boot/bootmgfw.efi
}

menuentry 'Anvil OS rescue (live Arch)' {
  insmod part_gpt
  insmod fat
  insmod chain
  search --no-floppy --label --set=root ANVILBOOT
  chainloader /EFI/BOOT/BOOTx64.EFI
}
EOF
grub-install --target=x86_64-efi --efi-directory=/efi --bootloader-id=AnvilOS
grub-mkconfig -o /boot/grub/grub.cfg

# --- Services (only small or socket-activated ones) ---------------------------------
systemctl enable iwd systemd-networkd systemd-resolved systemd-timesyncd fstrim.timer power-profiles-daemon bluetooth tailscaled libvirtd.socket
# ASUS fan profiles/curves and keyboard light (Fn+F5 and Fn+F2/F3 are handled by the kernel).
systemctl enable asusd.service 2>/dev/null || true
install -Dm644 /root/anvil-os/files/system/acpid-anvil /etc/acpi/events/anvil
install -Dm644 /root/anvil-os/files/system/90-anvil-g14.hwdb /etc/udev/hwdb.d/90-anvil-g14.hwdb
systemd-hwdb update
systemctl enable acpid.service

# --- Anvil OS commands and desktop config --------------------------------------
install -m755 "$F"/bin/* /usr/local/bin/
for d in hypr waybar foot mako rofi; do
  [[ -d $F/config/$d ]] && install -d "/home/$U/.config/$d" && cp -r "$F/config/$d/." "/home/$U/.config/$d/"
done
cat "$F/bashrc" >> "/home/$U/.bashrc"
chown -R "$U:$U" "/home/$U"
