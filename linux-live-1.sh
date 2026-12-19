#!/bin/bash
# linux-live-1.sh - creates the LVM layout before installing Linux.
# Run in the live environment BEFORE starting the installer.
#
# Usage:  sudo ./linux-live-1.sh /dev/<disk>        whole disk: partitions it automatically
#         sudo ./linux-live-1.sh /dev/<partition>   existing partition: only creates LVM on it
#
# Whole disk (GPT, ALL DATA ON THE DISK IS LOST):
#   booted in UEFI mode -> EFI system partition (EFI_SIZE, FAT32) + LVM partition
#   booted in BIOS mode -> BIOS boot partition (2 MiB) + LVM partition
#
# Sizes can be overridden via environment variables, e.g.:
#   sudo ROOT_SIZE=50G SWAP_SIZE=8G ./linux-live-1.sh /dev/nvme0n1
# ASSUME_YES=1 skips the confirmation prompt (used by partitioning-wizard.sh).
# shellcheck disable=SC2005,SC1111,SC2015  # echo "$(t ...)" adds the newline; German quotes are text
set -euo pipefail

VG="${VG:-linux}"
ROOT_SIZE="${ROOT_SIZE:-40G}"
PROGRAMS_SIZE="${PROGRAMS_SIZE:-30G}"   # 0 = no programs volume (linux-live-2.sh not needed)
SWAP_SIZE="${SWAP_SIZE:-1G}"
HOME_PERCENT="${HOME_PERCENT:-80}"   # percent of the remaining free space for /home
EFI_SIZE="${EFI_SIZE:-1G}"           # only used when partitioning a whole disk in UEFI mode
# MOUNT_TARGET=1: format all volumes and mount them under $TARGET, for installers that
# only offer an "expert mode" with LVM (e.g. Linux Mint 27 / LMDE live-installer).
# Default: auto (1 if live-installer is present, else 0).
TARGET="${TARGET:-/target}"
if [[ -z "${MOUNT_TARGET:-}" ]]; then
  if command -v live-installer >/dev/null || [[ -d /usr/lib/live-installer ]]; then MOUNT_TARGET=1; else MOUNT_TARGET=0; fi
fi
mount_target="$MOUNT_TARGET"

esp=""

# GPT partition type GUIDs
GUID_ESP="C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
GUID_BIOS="21686148-6449-6E6F-744E-656564454649"
GUID_LVM="E6D6D379-F507-44C2-A23C-238F2A3DF928"

source "$(dirname "$(readlink -f "$0")")/lang.sh"
start_log "$@"
die() { echo "$(t ERROR FEHLER): $*" >&2; exit 1; }
to_bytes() {
  numfmt --from=iec "$1" 2>/dev/null || die "$(t "Invalid size: $1 (use e.g. 40G)" "Ungültige Größe: $1 (z. B. 40G verwenden)")"; }

[[ $EUID -eq 0 ]] || die "$(t "Please run as root (sudo $0 ...)." "Bitte als root ausführen (sudo $0 ...).")"
[[ $# -eq 1 ]] || die "$(t "Usage: $0 /dev/<disk or partition>   (e.g. /dev/sda, /dev/nvme0n1 or /dev/sda2)" "Aufruf: $0 /dev/<Platte oder Partition>   (z. B. /dev/sda, /dev/nvme0n1 oder /dev/sda2)")"
target="$1"

[[ -b "$target" ]] || die "$(t "$target is not a block device." "$target ist kein Blockgerät.")"
if ! [[ "$HOME_PERCENT" =~ ^[0-9]+$ ]] || (( HOME_PERCENT < 1 || HOME_PERCENT > 100 )); then
  die "$(t "HOME_PERCENT must be between 1 and 100." "HOME_PERCENT muss zwischen 1 und 100 liegen.")"
fi

type=$(lsblk -dno TYPE "$target")
case "$type" in
  disk) mode=disk ;;
  part) mode=part ;;
  *)    die "$(t "$target is of type '$type' - only a disk or a partition is supported." "$target hat den Typ '$type' - nur Platten und Partitionen werden unterstützt.")" ;;
esac

with_programs=true
(( $(to_bytes "$PROGRAMS_SIZE") == 0 )) && with_programs=false   # accepts 0, 0G, 0M ...

if [[ -d /sys/firmware/efi ]]; then firmware=UEFI; else firmware=BIOS; fi

# Nothing on the target may be in use
if grep -q . <<< "$(lsblk -no MOUNTPOINTS "$target" 2>/dev/null)"; then
  die "$(t "$target (or one of its partitions) is mounted. Unmount it first." "$target (oder eine Partition darauf) ist eingehängt. Bitte zuerst aushängen.")"
fi
if [[ $mount_target == 1 ]] && mountpoint -q "$TARGET"; then
  die "$(t "$TARGET is already mounted. Unmount it first (umount -R $TARGET)." "$TARGET ist bereits eingehängt. Bitte zuerst aushängen (umount -R $TARGET).")"
fi
if [[ $mode == part ]] && pvs "$target" >/dev/null 2>&1; then
  die "$(t "$target is already an LVM physical volume." "$target ist bereits ein physisches LVM-Volume.")"
fi
# Whole disk: old LVM on it (e.g. from an earlier run) is removed after confirmation,
# but only if its volume groups do not extend to other disks.
old_pvs=() old_vgs=()
if [[ $mode == disk ]]; then
  while read -r pvname vgname; do
    [[ -n "$pvname" ]] || continue
    old_pvs+=("$pvname")
    [[ -n "$vgname" && " ${old_vgs[*]} " != *" $vgname "* ]] && old_vgs+=("$vgname")
  done < <(pvs --noheadings -o pv_name,vg_name 2>/dev/null | awk -v d="$target" 'index($1, d) == 1')
  for v in "${old_vgs[@]}"; do
    while read -r pvname; do
      [[ "$pvname" == "$target"* ]] \
        || die "$(t "Volume group '$v' also uses $pvname (another disk). Remove it manually first." "Die Volume-Gruppe '$v' nutzt auch $pvname (andere Platte). Bitte zuerst von Hand entfernen.")"
    done < <(pvs --noheadings -o pv_name -S vg_name="$v" | tr -d ' ')
  done
fi
if vgs "$VG" >/dev/null 2>&1 && [[ " ${old_vgs[*]} " != *" $VG "* ]]; then
  die "$(t "Volume group '$VG' already exists on another device. Set VG=<name> or remove it first." "Die Volume-Gruppe '$VG' existiert bereits auf einem anderen Gerät. VG=<name> setzen oder sie zuerst entfernen.")"
fi

# Space check (approx.; partition alignment and LVM metadata need a few MB)
avail_bytes=$(blockdev --getsize64 "$target")
if [[ $mode == disk ]]; then
  if [[ $firmware == UEFI ]]; then
    avail_bytes=$(( avail_bytes - $(to_bytes "$EFI_SIZE") ))
  else
    avail_bytes=$(( avail_bytes - 2*1024*1024 ))
  fi
fi
needed_bytes=0
for s in "$ROOT_SIZE" "$PROGRAMS_SIZE" "$SWAP_SIZE"; do
  needed_bytes=$(( needed_bytes + $(to_bytes "$s") ))
done
(( avail_bytes > needed_bytes + 64*1024*1024 )) \
  || die "$(t "$target is too small: about $(numfmt --to=iec "$avail_bytes") usable, at least $(numfmt --to=iec "$needed_bytes") needed. Set smaller sizes, e.g. ROOT_SIZE=15G PROGRAMS_SIZE=8G." "$target ist zu klein: etwa $(numfmt --to=iec "$avail_bytes") nutzbar, mindestens $(numfmt --to=iec "$needed_bytes") nötig. Kleinere Größen setzen, z. B. ROOT_SIZE=15G PROGRAMS_SIZE=8G.")"

echo "$(t "Target ($firmware mode):" "Ziel ($firmware-Modus):")"
lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS "$target"
echo
if [[ $mode == disk ]]; then
  echo "$(t "The disk will be WIPED and get a new GPT partition table:" "Die Platte wird GELÖSCHT und bekommt eine neue GPT-Partitionstabelle:")"
  if [[ $firmware == UEFI ]]; then
    echo "  1  $(t "EFI system partition" "EFI-Systempartition ")  $EFI_SIZE (FAT32)"
  else
    echo "  1  $(t "BIOS boot partition " "BIOS-Boot-Partition ")  2M"
  fi
  echo "  2  LVM                   $(t "rest of the disk" "restliche Platte")"
  echo
fi
cat <<EOF
$(t "The following will be created in VG '$VG':" "Folgendes wird in der VG '$VG' angelegt:")
  root      $ROOT_SIZE
  programs  $([[ $with_programs == true ]] && echo "$PROGRAMS_SIZE" || t "- (disabled)" "- (deaktiviert)")
  swap      $SWAP_SIZE
  home      ${HOME_PERCENT}% $(t "of the remaining free space" "des restlichen freien Platzes")

$(t "ALL DATA ON $target WILL BE LOST." "ALLE DATEN AUF $target GEHEN VERLOREN.")
EOF
if (( ${#old_pvs[@]} )); then
  echo "$(t "Existing LVM on $target will be removed:" "Vorhandenes LVM auf $target wird entfernt:") VG ${old_vgs[*]:-(-)}, PV ${old_pvs[*]}"
fi
[[ $mount_target == 1 ]] && echo "$(t "Expert-mode installer: all volumes will be formatted and mounted under $TARGET." "Installer mit Expertenmodus: alle Volumes werden formatiert und unter $TARGET eingehängt.")"
if [[ "${ASSUME_YES:-}" == 1 ]]; then
  echo "$(t "Confirmed via ASSUME_YES=1." "Bestätigt über ASSUME_YES=1.")"
else
  read -r -p "$(t "Type YES to continue: " "Zum Fortfahren YES eingeben: ")" answer
  [[ "$answer" == "YES" ]] || die "$(t "Aborted." "Abgebrochen.")"
fi

# show every command from here on
PS4='>>> '
set -x

if [[ $mode == disk ]]; then
  for v in "${old_vgs[@]}"; do
    vgchange -an "$v"
    vgremove -ff -y "$v"
  done
  for p in "${old_pvs[@]}"; do
    pvremove -ff -y "$p"
  done
  wipefs -a "$target"
  if [[ $firmware == UEFI ]]; then
    first="size=$EFI_SIZE, type=$GUID_ESP, name=\"EFI system partition\""
  else
    first="size=2MiB, type=$GUID_BIOS, name=\"BIOS boot partition\""
  fi
  sfdisk --wipe always --wipe-partitions always "$target" <<EOF
label: gpt
$first
type=$GUID_LVM, name="LVM"
EOF
  partprobe "$target" 2>/dev/null || true
  udevadm settle

  # partition device names (handles /dev/sda1 as well as /dev/nvme0n1p1)
  mapfile -t parts < <(lsblk -lnpo NAME,TYPE "$target" | awk '$2 == "part" {print $1}')
  (( ${#parts[@]} == 2 )) || die "$(t "Expected 2 partitions on $target after partitioning, found ${#parts[@]}." "Nach dem Partitionieren 2 Partitionen auf $target erwartet, gefunden: ${#parts[@]}.")"
  if [[ $firmware == UEFI ]]; then
    mkfs.vfat -F 32 -n EFI "${parts[0]}"
    esp="${parts[0]}"
  fi
  pv="${parts[1]}"
else
  pv="$target"
  if [[ $firmware == UEFI ]]; then
    # use an existing EFI system partition (not formatted)
    esp=$(lsblk -pnro NAME,PARTTYPE | awk -v g="${GUID_ESP,,}" 'tolower($2) == g {print $1; exit}')
  fi
fi

pvcreate "$pv"
vgcreate "$VG" "$pv"
lvcreate -W y -y -L "$ROOT_SIZE"     -n root     "$VG"
[[ $with_programs == true ]] && lvcreate -W y -y -L "$PROGRAMS_SIZE" -n programs "$VG"
lvcreate -W y -y -L "$SWAP_SIZE"     -n swap     "$VG"
lvcreate -W y -y -l "${HOME_PERCENT}%FREE" -n home "$VG"

# --- expert-mode installers: format and mount everything under /target ---
if [[ $mount_target == 1 ]]; then
  mkfs.ext4 -F -L root "/dev/$VG/root"
  mkfs.ext4 -F -L home "/dev/$VG/home"
  [[ $with_programs == true ]] && mkfs.ext4 -F -L programs "/dev/$VG/programs"
  mkswap -L swap "/dev/$VG/swap"

  mkdir -p "$TARGET"
  mount "/dev/$VG/root" "$TARGET"
  mkdir -p "$TARGET/home"
  mount "/dev/$VG/home" "$TARGET/home"
  if [[ $with_programs == true ]]; then
    mkdir -p "$TARGET/programs"
    mount "/dev/$VG/programs" "$TARGET/programs"
  fi
  if [[ -n "$esp" ]]; then
    mkdir -p "$TARGET/boot/efi"
    mount "$esp" "$TARGET/boot/efi"
  fi
fi

# state for linux-live-target.sh (replaces the one of an earlier run)
printf 'VG=%s\nMODE=new\nMOUNT_TARGET=%s\nSWAP_DEV=/dev/%s/swap\n' "$VG" "$mount_target" "$VG" > /tmp/partitioning-state
rm -f /tmp/partitioning-fstab-extra /tmp/partitioning-fstab-old

{ set +x; } 2>/dev/null
echo
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS "$target"
echo
wizard_hint=""
[[ -n "${WIZARD:-}" ]] && wizard_hint=" $(t "(or step 2 in the wizard)" "(oder Schritt 2 im Assistenten)")"
if [[ $mount_target == 1 ]]; then
  if [[ $PARTITIONING_LANG == de ]]; then
    cat <<EOF
Fertig. Alles ist formatiert und unter $TARGET eingehängt.
Weiter:
  1. Den Installer starten (sudo live-installer-expert-mode), als Installationsart die manuelle
     Partitionierung wählen und auf der Seite „Partitionierung“ auf „Expertenmodus“ klicken.
  2. Wenn der Installer anhält und verlangt, /etc/fstab zu schreiben, ausführen:
       sudo $(dirname "$(readlink -f "$0")")/linux-live-target.sh$wizard_hint
     Danach die Installation fortsetzen.
EOF
  else
    cat <<EOF
Done. Everything is formatted and mounted under $TARGET.
Next:
  1. Start the installer (sudo live-installer-expert-mode), choose manual partitioning as
     installation type and click "Expert mode" on the "Partitioning" page.
  2. When the installer pauses and asks you to write /etc/fstab, run:
       sudo $(dirname "$(readlink -f "$0")")/linux-live-target.sh$wizard_hint
     Then continue the installation.
EOF
  fi
  [[ -z "$esp" && $firmware == UEFI ]] && t "WARNING: no EFI system partition found - mount it at $TARGET/boot/efi yourself." "WARNUNG: keine EFI-Systempartition gefunden - bitte selbst unter $TARGET/boot/efi einhängen." && echo
else
  t "Done. Now start the installer (manual partitioning) and assign:" "Fertig. Jetzt den Installer starten (manuelle Partitionierung) und zuordnen:"; echo
  echo -n "  $VG-root -> ext4 /,  "
  [[ $with_programs == true ]] && echo -n "$VG-programs -> ext4 /programs,  "
  echo "$VG-swap -> swap,  $VG-home -> ext4 /home"
  [[ -n "$esp" ]] && echo "  $esp -> $(t "EFI system partition" "EFI-Systempartition")"
  [[ $firmware == BIOS ]] && echo "  $(t "Boot loader: install to the disk" "Bootloader: auf die Platte installieren")"
  if [[ $with_programs == true ]]; then
    t "After the installation, do NOT reboot yet: run linux-live-2.sh first." "Nach der Installation NICHT neu starten: zuerst linux-live-2.sh ausführen."; echo
  else
    t "No programs volume: linux-live-2.sh is not needed, you can reboot after the installation." "Kein programs-Volume: linux-live-2.sh wird nicht gebraucht, nach der Installation kann neu gestartet werden."; echo
  fi
fi
exit 0
