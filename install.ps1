# Anvil OS - Windows stage.
# Paste into PowerShell on the laptop:
#   irm https://raw.githubusercontent.com/DirT85/anvil-os/master/install.ps1 | iex
#
# What it does (asks before anything changes the disk):
#   1. Checks: UEFI, GPT disk, BitLocker, Secure Boot, room to shrink C:.
#   2. Shrinks C: by 152 GB: 2 GB installer partition (ANVILBOOT) + 150 GB left free for Linux.
#   3. Copies the official Arch ISO (checksum-verified) and the Anvil OS scripts onto ANVILBOOT.
#   4. Reboots once into the installer. The Linux side only uses that free space.
# Safe to run again: it picks up where it left off.
#
# Overrides (set before running):  $env:ANVIL_LINUX_GB = 150   $env:ANVIL_YES = 1 (no prompts)

function Invoke-AnvilOS {
  $ErrorActionPreference = 'Stop'
  $Repo    = 'DirT85/anvil-os'
  $Branch  = 'master'
  $SelfUrl = "https://raw.githubusercontent.com/$Repo/$Branch/install.ps1"
  $LinuxGB = if ($env:ANVIL_LINUX_GB) { [int]$env:ANVIL_LINUX_GB } else { 150 }
  $StageGB = 2
  $Label   = 'ANVILBOOT'
  $IsoBase = 'https://geo.mirror.pkgbuild.com/iso/latest'
  $Yes     = [bool]$env:ANVIL_YES

  function Step($m) { Write-Host "`n==> $m" -ForegroundColor Cyan }
  function Info($m) { Write-Host "    $m" }
  function Warn($m) { Write-Host "    $m" -ForegroundColor Yellow }
  function Confirm($q) {
    if ($Yes) { Write-Host "    $q -> yes (ANVIL_YES)"; return $true }
    return ((Read-Host "    $q [y/N]") -match '^(y|yes)$')
  }
  function WriteLF($path, $text) { [IO.File]::WriteAllText($path, ($text -replace "`r`n", "`n")) }

  # --- Elevate ------------------------------------------------------------------
  $me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
  if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "Needs admin - opening an elevated PowerShell (click Yes)..." -ForegroundColor Yellow
    Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -NoExit -Command `"irm $SelfUrl | iex`""
    return
  }

  # --- Preflight ----------------------------------------------------------------
  Step 'Checking this PC'
  if ($env:firmware_type -ne 'UEFI') { throw "This PC boots in legacy BIOS mode; Anvil OS needs UEFI." }
  $cPart = Get-Partition -DriveLetter C
  $disk  = Get-Disk -Number $cPart.DiskNumber
  if ($disk.PartitionStyle -ne 'GPT') { throw "Disk $($disk.Number) is $($disk.PartitionStyle), not GPT." }
  Info "Disk: $($disk.FriendlyName), $([math]::Round($disk.Size/1GB)) GB"
  Info "C: is $([math]::Round($cPart.Size/1GB)) GB"

  $secureBoot = $false
  try { $secureBoot = Confirm-SecureBootUEFI } catch { }
  Info "Secure Boot: $(if ($secureBoot) {'ON'} else {'off'})"

  $bl = Get-CimInstance -Namespace 'root\cimv2\Security\MicrosoftVolumeEncryption' -ClassName Win32_EncryptableVolume -Filter "DriveLetter='C:'" -ErrorAction SilentlyContinue
  $blOn = $bl -and $bl.ProtectionStatus -eq 1
  Info "BitLocker on C: $(if ($blOn) {'ON'} else {'off'})"

  $stageVol = Get-Volume -FileSystemLabel $Label -ErrorAction SilentlyContinue | Select-Object -First 1

  # --- Stage (first run only) ----------------------------------------------------
  if (-not $stageVol) {
    $shrink = [int64]($LinuxGB + $StageGB) * 1GB
    $newC   = $cPart.Size - $shrink
    $sup    = Get-PartitionSupportedSize -DriveLetter C
    if ($newC -lt $sup.SizeMin) {
      $hib = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name HibernateEnabled -ErrorAction SilentlyContinue).HibernateEnabled
      if ($hib -eq 1) {
        Warn 'Not enough movable space yet. Turning off hibernation frees its file (often 6-12 GB).'
        powercfg /h off
        $sup = Get-PartitionSupportedSize -DriveLetter C
      }
    }
    # The page file is often parked at the very end of C:, where Windows can't move it.
    # Fix: turn it off for one restart, shrink, then turn it back on.
    $pfMarker = "$env:ProgramData\anvil-os\pagefile-off"
    $needPagefileRestart = ($newC -lt $sup.SizeMin) -and [bool](Get-CimInstance Win32_PageFileUsage)
    # Still blocked (typically by a piece of $MFT, which Windows never moves): Windows makes
    # only the small installer partition, and the Linux installer frees the rest with
    # ntfsresize, which can relocate it.
    $ntfsShrinkGB = 0
    if (($newC -lt $sup.SizeMin) -and -not $needPagefileRestart) {
      $max = [math]::Floor(($cPart.Size - $sup.SizeMin) / 1GB)
      if ($max -lt $StageGB) { throw "Windows can only shrink C: by $max GB right now (need $StageGB for the installer)." }
      $ntfsShrinkGB = $LinuxGB
      $newC = $cPart.Size - [int64]$StageGB * 1GB
    }

    Step 'Plan'
    Info "C: $([math]::Round($cPart.Size/1GB)) GB -> $([math]::Round($newC/1GB)) GB"
    Info "New: $StageGB GB '$Label' (installer, later a rescue system) + $LinuxGB GB free for Linux"
    Info 'Also: Fast Startup off (it locks the disk), clock set to UTC so Windows/Linux agree.'
    if ($needPagefileRestart) { Info 'First: the page file is in the way. It goes off for one restart, then straight back on.' }
    if ($ntfsShrinkGB) {
      Warn "Windows can only move enough for the $StageGB GB installer partition (a piece of its file table is stuck"
      Warn "near the end of C:). The Linux installer will shrink C: by the other $ntfsShrinkGB GB with ntfsresize"
      Warn '(dry run first; it asks before changing anything). Back up anything irreplaceable first.'
    }
    if (-not (Confirm 'Continue?')) { Write-Host 'Stopped. Nothing changed.'; return }

    if ($blOn) {
      Step 'BitLocker'
      Warn 'Booting Windows from the Linux boot menu changes what BitLocker measures, so it would'
      Warn 'ask for the 48-digit recovery key at every such boot. Make sure your key is saved'
      Warn '(https://aka.ms/myrecoverykey) before going on.'
      if (Confirm 'Suspend BitLocker protection on C: (data stays encrypted; resume any time with Resume-BitLocker C:)?') {
        Suspend-BitLocker -MountPoint 'C:' -RebootCount 0 | Out-Null
        $blOn = $false
        Info 'Suspended.'
      } else {
        Warn 'Kept on. To boot Windows without the key, pick "Windows Boot Manager" from the F12/Esc boot menu.'
      }
    }

    Step 'Windows settings for dual boot'
    New-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -Name HiberbootEnabled -Value 0 -PropertyType DWord -Force | Out-Null
    New-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\TimeZoneInformation' -Name RealTimeIsUniversal -Value 1 -PropertyType DWord -Force | Out-Null
    Info 'Fast Startup off; hardware clock = UTC.'

    if ($needPagefileRestart) {
      Step 'Turning the page file off for one restart'
      $cs = Get-CimInstance Win32_ComputerSystem
      Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $false }
      Get-CimInstance Win32_PageFileSetting | Remove-CimInstance
      New-Item -ItemType Directory -Force (Split-Path $pfMarker) | Out-Null
      Set-Content $pfMarker '1'
      if ($blOn) { Suspend-BitLocker -MountPoint 'C:' -RebootCount 2 | Out-Null }
      if ($secureBoot) {
        Warn 'Restarting into firmware (BIOS/UEFI) setup. There:'
        Warn '  1. Find "Secure Boot" (usually under Security or Boot) and set it to Disabled. Save & exit.'
        Warn '  2. Windows starts again. Paste the same install command once more to continue.'
        if (Confirm 'Restart into firmware setup now?') { shutdown /r /fw /t 5 }
      } else {
        Warn 'After the restart, paste the same install command once more to continue.'
        if (Confirm 'Restart now?') { shutdown /r /t 5 }
      }
      return
    }

    Step "Shrinking C: (can take a few minutes)"
    Resize-Partition -DriveLetter C -Size $newC
    if (Test-Path $pfMarker) {
      $cs = Get-CimInstance Win32_ComputerSystem
      Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true }
      Remove-Item $pfMarker
      Info 'Page file turned back on (Windows recreates it on the next start).'
    }
    $p = New-Partition -DiskNumber $disk.Number -Size ([int64]$StageGB * 1GB) -AssignDriveLetter
    $stageVol = Format-Volume -Partition $p -FileSystem FAT32 -NewFileSystemLabel $Label -Confirm:$false
    Info "Created $Label as $($p.DriveLetter):"
    WriteLF "$($p.DriveLetter):\anvil-ntfs-shrink-gb.txt" "$ntfsShrinkGB`n"
  }

  # Make sure the staging partition has a drive letter.
  $stagePart = Get-Partition -Volume $stageVol
  if (-not $stagePart.DriveLetter -or $stagePart.DriveLetter -eq [char]0) {
    $stagePart | Add-PartitionAccessPath -AssignDriveLetter
    $stagePart = Get-Partition -Volume (Get-Volume -FileSystemLabel $Label)
  }
  $S = "$($stagePart.DriveLetter):"

  # --- Arch ISO -----------------------------------------------------------------
  if (-not (Test-Path "$S\arch\x86_64\airootfs.sfs")) {
    Step 'Downloading the Arch Linux installer ISO (~1.4 GB)'
    $tmp = Join-Path $env:TEMP 'anvil-os'
    New-Item -ItemType Directory -Force $tmp | Out-Null
    $sums = (curl.exe -fsSL "$IsoBase/sha256sums.txt") -split "`n"
    $line = $sums | Where-Object { $_ -match '^([0-9a-f]{64})\s+(archlinux-\d{4}\.\d\d\.\d\d-x86_64\.iso)\s*$' } | Select-Object -First 1
    if (-not $line) { throw 'Could not read the ISO checksum list.' }
    $null = $line -match '^([0-9a-f]{64})\s+(\S+)'
    $wantHash = $Matches[1]; $isoName = $Matches[2]
    $iso = Join-Path $tmp $isoName
    if (-not (Test-Path $iso) -or (Get-FileHash $iso -Algorithm SHA256).Hash -ne $wantHash) {
      curl.exe -fL --retry 5 -o $iso "$IsoBase/$isoName"
      if ($LASTEXITCODE -ne 0) { throw 'ISO download failed.' }
    }
    Step 'Verifying checksum'
    if ((Get-FileHash $iso -Algorithm SHA256).Hash -ne $wantHash) { Remove-Item $iso; throw 'Checksum mismatch - deleted the ISO. Re-run.' }
    Info "OK ($isoName)"

    Step "Copying the installer onto $Label"
    $img = Mount-DiskImage -ImagePath $iso -PassThru
    try {
      $isoDrive = "$(($img | Get-Volume).DriveLetter):"
      robocopy "$isoDrive\" "$S\" /E /NFL /NDL /NJH /NP | Out-Null
      if ($LASTEXITCODE -ge 8) { throw "Copy failed (robocopy $LASTEXITCODE)." }
    } finally { Dismount-DiskImage -ImagePath $iso | Out-Null }
  }

  # --- Anvil OS scripts (refreshed every run) ------------------------------------
  Step 'Getting the Anvil OS scripts'
  $tmp = Join-Path $env:TEMP 'anvil-os'
  New-Item -ItemType Directory -Force $tmp | Out-Null
  $zip = Join-Path $tmp 'repo.zip'
  curl.exe -fsSL -o $zip "https://codeload.github.com/$Repo/zip/refs/heads/$Branch"
  if ($LASTEXITCODE -ne 0) { throw 'Could not download the Anvil OS scripts.' }
  $ex = Join-Path $tmp 'repo'
  Remove-Item -Recurse -Force $ex -ErrorAction SilentlyContinue
  Expand-Archive $zip $ex
  $src = Get-ChildItem $ex -Directory | Select-Object -First 1
  Remove-Item -Recurse -Force "$S\anvil-os" -ErrorAction SilentlyContinue
  Copy-Item -Recurse "$($src.FullName)\linux" "$S\anvil-os"

  # Settings the Linux side reads.
  $tzMap = @{
    'Eastern Standard Time'='America/New_York'; 'Central Standard Time'='America/Chicago'
    'Mountain Standard Time'='America/Denver'; 'US Mountain Standard Time'='America/Phoenix'
    'Pacific Standard Time'='America/Los_Angeles'; 'Alaskan Standard Time'='America/Anchorage'
    'Hawaiian Standard Time'='Pacific/Honolulu'; 'GMT Standard Time'='Europe/London'
    'W. Europe Standard Time'='Europe/Berlin'; 'Central Europe Standard Time'='Europe/Budapest'
    'Romance Standard Time'='Europe/Paris'; 'AUS Eastern Standard Time'='Australia/Sydney'
    'UTC'='UTC'
  }
  $tz = $tzMap[(Get-TimeZone).Id]; if (-not $tz) { $tz = '' }
  $user = ($env:USERNAME.ToLower() -replace '[^a-z0-9_-]', '')
  if ($user -notmatch '^[a-z_]') { $user = 'anvil' }
  WriteLF "$S\anvil-os\config.env" @"
ANVIL_USER=$user
ANVIL_HOSTNAME=anvil-laptop
ANVIL_TIMEZONE=$tz
ANVIL_MIN_GB=$([math]::Min(40, $LinuxGB))
ANVIL_NTFS_SHRINK_GB=$(if (Test-Path "$S\anvil-ntfs-shrink-gb.txt") { (Get-Content "$S\anvil-ntfs-shrink-gb.txt" -Raw).Trim() } else { 0 })

"@

  # Wi-Fi the laptop is on now, so the installer can get online by itself. Deleted after install.
  $ssid = ((netsh wlan show interfaces) | Select-String '^\s*SSID\s*:\s*(.+)$' | Select-Object -First 1)
  if ($ssid) {
    $ssid = $ssid.Matches[0].Groups[1].Value.Trim()
    $keyLine = (netsh wlan show profile name="$ssid" key=clear) | Select-String 'Key Content\s*:\s*(.+)$' | Select-Object -First 1
    if ($keyLine) {
      WriteLF "$S\anvil-os\wifi.txt" "$ssid`n$($keyLine.Matches[0].Groups[1].Value.Trim())`n"
      Info "Wi-Fi '$ssid' handed to the installer."
    }
  }

  # SSH keys allowed into this PC are also allowed into the installer and the new system.
  $keys = @("$env:ProgramData\ssh\administrators_authorized_keys", "$env:USERPROFILE\.ssh\authorized_keys") |
    Where-Object { Test-Path $_ } | ForEach-Object { Get-Content $_ } | Where-Object { $_ -match '^(ssh-|ecdsa-)' } | Select-Object -Unique
  if ($keys) { WriteLF "$S\anvil-os\authorized_keys" (($keys -join "`n") + "`n"); Info "$(@($keys).Count) SSH key(s) carried over." }

  # --- Boot entries on ANVILBOOT --------------------------------------------------
  # Point archiso at this partition by label, and add an entry that runs our installer.
  # Files copied off an ISO keep its read-only flag.
  Get-ChildItem "$S\loader" -Recurse -File | ForEach-Object { $_.IsReadOnly = $false }
  $entries = Get-ChildItem "$S\loader\entries\*.conf" | Where-Object { $_.Name -notlike '00-anvil*' }
  foreach ($e in $entries) {
    $t = [IO.File]::ReadAllText($e.FullName)
    $t = $t -replace 'archisosearchuuid=\S+', "archisolabel=$Label" -replace 'archisolabel=\S+', "archisolabel=$Label"
    WriteLF $e.FullName $t
  }
  $base = $entries | Where-Object { $_.Name -notmatch 'speech|accessib' -and (Get-Content $_.FullName -Raw) -match '(?m)^linux\s' } | Sort-Object Name | Select-Object -First 1
  if (-not $base) { throw 'Could not find the ISO boot entry.' }
  $t = [IO.File]::ReadAllText($base.FullName)
  $t = $t -replace '(?m)^title\s.*$', 'title    Anvil OS installer'
  $t = $t -replace '(?m)^(options\s.*)$', '$1 copytoram=n script=/run/archiso/bootmnt/anvil-os/autoinstall.sh'
  WriteLF "$S\loader\entries\00-anvil-install.conf" $t
  WriteLF "$S\loader\loader.conf" "default 00-anvil-install.conf`ntimeout 3`n"
  WriteLF "$S\anvil-os\rescue-entry.txt" "$($base.Name)`n"

  # --- Secure Boot must be off (the Arch installer isn't Microsoft-signed) ----------
  if ($secureBoot) {
    Step 'One manual step: turn Secure Boot off'
    Warn 'Everything is staged. Now:'
    Warn '  1. The PC restarts into its firmware (BIOS/UEFI) setup.'
    Warn '  2. Find "Secure Boot" (usually under Security or Boot) and set it to Disabled. Save & exit.'
    Warn '  3. Windows starts again. Paste the same install command once more to continue.'
    if ($blOn) { Suspend-BitLocker -MountPoint 'C:' -RebootCount 2 | Out-Null }
    if (Confirm 'Restart into firmware setup now?') { shutdown /r /fw /t 5 }
    return
  }

  # --- Boot into the installer once ----------------------------------------------
  Step 'Setting the next boot to the Anvil OS installer'
  $idFile = "$S\anvil-os\bcd-id.txt"
  $id = $null
  $prev = Join-Path $tmp 'bcd-id.txt'
  if (Test-Path $prev) { $id = (Get-Content $prev -Raw).Trim(); bcdedit /enum $id *> $null; if ($LASTEXITCODE -ne 0) { $id = $null } }
  if (-not $id) {
    $out = bcdedit /copy '{bootmgr}' /d 'Anvil OS Installer'
    $id = [regex]::Match(($out -join ' '), '\{[0-9a-fA-F-]{36}\}').Value
    if (-not $id) { throw "bcdedit did not return an id: $out" }
    Set-Content -Encoding ASCII $prev $id
  }
  bcdedit /set $id device "partition=$S" | Out-Null
  bcdedit /set $id path '\EFI\BOOT\BOOTx64.EFI' | Out-Null
  bcdedit /set '{fwbootmgr}' bootsequence $id | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'Could not set the one-time boot entry.' }
  Copy-Item $prev $idFile -Force
  if ($blOn) { Suspend-BitLocker -MountPoint 'C:' -RebootCount 2 | Out-Null }

  Step 'Ready'
  Info 'On restart the Anvil OS installer starts by itself (it asks before touching the disk).'
  Info 'If Windows starts instead: restart, tap F12 (or Esc/F9 on some laptops) and pick "Anvil OS Installer" or the ANVILBOOT partition.'
  if (Confirm 'Restart now?') { shutdown /r /t 5 } else { Info 'Restart whenever you are ready.' }
}

try { Invoke-AnvilOS } catch { Write-Host "`nERROR: $($_.Exception.Message)" -ForegroundColor Red }
