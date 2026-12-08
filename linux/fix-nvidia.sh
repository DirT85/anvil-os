#!/usr/bin/env bash
# One-time fix for installs where the NVIDIA setup was skipped. Run: sudo bash fix-nvidia.sh
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo 'Run with sudo.'; exit 1; }
printf 'options nvidia NVreg_DynamicPowerManagement=0x02 NVreg_PreserveVideoMemoryAllocations=1\n' > /etc/modprobe.d/nvidia-anvil.conf
cat > /etc/udev/rules.d/80-nvidia-pm.rules <<'R'
ACTION=="bind", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x030000", TEST=="power/control", ATTR{power/control}="auto"
ACTION=="bind", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x030200", TEST=="power/control", ATTR{power/control}="auto"
ACTION=="unbind", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x030000", TEST=="power/control", ATTR{power/control}="on"
ACTION=="unbind", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{class}=="0x030200", TEST=="power/control", ATTR{power/control}="on"
R
sed -i -E 's/^(HOOKS=.*) kms /\1 /' /etc/mkinitcpio.conf
systemctl enable nvidia-suspend.service nvidia-resume.service nvidia-hibernate.service
mkinitcpio -P >/dev/null
# Apply power control now too (the module option needs the reboot).
for d in /sys/bus/pci/devices/*; do
  [[ $(cat "$d/vendor") == 0x10de ]] && [[ -w $d/power/control ]] && echo auto > "$d/power/control"
done
echo 'Done. Reboot (sudo reboot) to finish.'
