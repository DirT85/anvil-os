#!/usr/bin/env bash
# Shrinks the Windows (NTFS) partition from Linux, for when Windows itself can't move
# what's in the way (usually a piece of $MFT). Sourced by autoinstall.sh.
# Sizes in sysfs are always 512-byte units, whatever the disk's sector size.

# The NTFS partition that ends just before ANVILBOOT (that's C:, which Windows shrank
# to make room for it). Prints the device, or fails.
find_windows_part() {
  local disk=$1 stage=$2 stage_start p ps pz best=""
  stage_start=$(cat "/sys/class/block/${stage##*/}/start")
  for p in $(lsblk -lnpo NAME,FSTYPE "$disk" | awk '$2=="ntfs"{print $1}'); do
    ps=$(cat "/sys/class/block/${p##*/}/start"); pz=$(cat "/sys/class/block/${p##*/}/size")
    # Ends at most 16 MiB before ANVILBOOT (alignment gap).
    if (( ps + pz <= stage_start && stage_start - (ps + pz) <= 32768 )); then best=$p; fi
  done
  [[ -n $best ]] || return 1
  # Make sure it really is the Windows system partition.
  local m; m=$(mktemp -d)
  if mount -t ntfs3 -o ro "$best" "$m" 2>/dev/null; then
    local ok=0; [[ -d $m/Windows/System32 ]] && ok=1
    umount "$m"; rmdir "$m"
    (( ok )) || return 1
  else
    rmdir "$m"; return 1   # dirty/hibernated volumes won't mount: refuse to touch them
  fi
  echo "$best"
}

# New filesystem/partition size in bytes for freeing <gb> GiB, 1 MiB aligned.
windows_new_bytes() {
  local part=$1 gb=$2 cur
  cur=$(( $(cat "/sys/class/block/${part##*/}/size") * 512 ))
  echo $(( (cur - gb * 1024 * 1024 * 1024) / 1048576 * 1048576 ))
}

ensure_ntfsresize() {
  command -v ntfsresize >/dev/null || pacman -Sy --noconfirm --needed ntfsprogs >/dev/null
}

# Dry run: no changes. Fails if ntfsresize can't do it.
windows_shrink_check() {
  local part=$1 gb=$2
  ensure_ntfsresize
  ntfsresize --no-action --no-progress-bar --size "$(windows_new_bytes "$part" "$gb")" "$part"
}

# The real thing: filesystem first, then the partition entry (same start, GUID, type, name).
windows_shrink() {
  local part=$1 disk=$2 gb=$3 new ss num before after
  new=$(windows_new_bytes "$part" "$gb")
  ss=$(blockdev --getss "$disk")
  num=$(cat "/sys/class/block/${part##*/}/partition")
  sfdisk --dump "$disk" > /root/partition-table-before-shrink.sfdisk
  echo y | ntfsresize --size "$new" "$part"   # progress shows on screen
  before=$(sfdisk --dump "$disk" | grep -E "^${part} :" | sed -E 's/size= *[0-9]+, //')
  echo ",$(( new / ss ))" | sfdisk --no-reread --no-tell-kernel -N "$num" "$disk"
  after=$(sfdisk --dump "$disk" | grep -E "^${part} :" | sed -E 's/size= *[0-9]+, //')
  if [[ $before != "$after" ]]; then
    echo "Partition entry changed more than its size; restoring the table." >&2
    sfdisk --no-reread --no-tell-kernel "$disk" < /root/partition-table-before-shrink.sfdisk
    return 1
  fi
  partx -u "$disk" 2>/dev/null || partprobe "$disk" || true
  udevadm settle
}
