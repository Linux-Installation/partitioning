#!/bin/bash
# linux-live-2.sh - moves flatpak and snap data to the programs LV.
# Run in the live environment AFTER the installation and BEFORE rebooting.
#
# Usage:  sudo ./linux-live-2.sh            (VG defaults to "linux")
#         sudo VG=myvg ./linux-live-2.sh
# shellcheck disable=SC2005,SC1111,SC2015  # echo "$(t ...)" adds the newline; German quotes are text
set -euo pipefail
shopt -s dotglob nullglob   # move hidden files too; empty directories are fine

VG="${VG:-linux}"
# TARGET_MOUNTED=/target: use an already mounted target system (expert-mode installers)
TARGET_MOUNTED="${TARGET_MOUNTED:-}"
if [[ -n "$TARGET_MOUNTED" ]]; then
  ROOT_MNT="$TARGET_MOUNTED"
  PROG_MNT="$TARGET_MOUNTED/programs"
else
  ROOT_MNT="/media/root"
  PROG_MNT="/media/programs"
fi
FSTAB="$ROOT_MNT/etc/fstab"
MARKER="# partitioning: bind mounts to /programs"
BIND_OPTS="bind,x-systemd.requires-mounts-for=/programs"

source "$(dirname "$(readlink -f "$0")")/lang.sh"
start_log "$@"
die() { echo "$(t ERROR FEHLER): $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "$(t "Please run as root (sudo $0)." "Bitte als root ausführen (sudo $0).")"
if [[ -n "$TARGET_MOUNTED" ]]; then
  # already mounted target (expert mode, refresh): decide by what is mounted, LV names may differ
  if ! mountpoint -q "$PROG_MNT"; then
    echo "$(t "No programs volume mounted at $PROG_MNT - nothing to do." "Kein programs-Volume unter $PROG_MNT eingehängt - nichts zu tun.")"
    exit 0
  fi
else
  [[ -e "/dev/$VG/root" ]] || die "$(t "/dev/$VG/root not found. Set VG=<name> correctly." "/dev/$VG/root nicht gefunden. VG=<name> richtig setzen.")"
  if [[ ! -e "/dev/$VG/programs" ]]; then
    echo "$(t "No programs volume in VG '$VG' (PROGRAMS_SIZE=0) - nothing to do." "Kein programs-Volume in der VG '$VG' (PROGRAMS_SIZE=0) - nichts zu tun.")"
    exit 0
  fi
fi

mounted=()
# shellcheck disable=SC2329  # called via trap
cleanup() {
  for (( i=${#mounted[@]}-1; i>=0; i-- )); do umount "${mounted[i]}" || true; done
}
trap cleanup EXIT

mount_lv() {   # mount_lv <lv> <mountpoint>
  mkdir -p "$2"
  mountpoint -q "$2" && die "$(t "$2 is already mounted." "$2 ist bereits eingehängt.")"
  mount "/dev/$VG/$1" "$2"
  mounted+=("$2")
}

if [[ -n "$TARGET_MOUNTED" ]]; then
  mountpoint -q "$ROOT_MNT" || die "$(t "$ROOT_MNT is not mounted." "$ROOT_MNT ist nicht eingehängt.")"
  mountpoint -q "$PROG_MNT" || die "$(t "$PROG_MNT is not mounted." "$PROG_MNT ist nicht eingehängt.")"
else
  mount_lv root "$ROOT_MNT"
  mount_lv programs "$PROG_MNT"
fi

[[ -f "$FSTAB" ]] || die "$(t "$FSTAB not found - is the installation finished?" "$FSTAB nicht gefunden - ist die Installation abgeschlossen?")"
grep -qF "$MARKER" "$FSTAB" && die "$(t "The script has already run on this installation (marker in fstab)." "Das Skript ist auf dieser Installation schon gelaufen (Markierung in der fstab).")"
grep -qE '[[:space:]]/programs[[:space:]]' "$FSTAB" \
  || die "$(t "No /programs entry in $FSTAB - was programs assigned as /programs in the installer?" "Kein /programs-Eintrag in $FSTAB - wurde programs im Installer als /programs zugewiesen?")"

# move_dir <relative path>: moves /<path> from root to /programs/<path>
# and leaves an empty directory behind as the bind mount target.
move_dir() {
  local src="$ROOT_MNT/$1" dst="$PROG_MNT/$1" how=moved
  mkdir -p "$dst"
  if [[ -L "$src" ]]; then
    how=kept
    rm "$src"                      # symlink from older script versions
  elif [[ -d "$src" ]]; then
    local entries=("$src"/*) existing=("$dst"/*)
    if (( ${#existing[@]} )); then
      how=kept
      # kept /programs (refresh): its data wins, the installer's version is put aside
      if (( ${#entries[@]} )); then
        rm -rf "$src.installer-default"
        mv -- "$src" "$src.installer-default"
        echo "$(t "Kept existing /programs/$1, the new default is in /$1.installer-default" "Vorhandenes /programs/$1 behalten, die neue Vorgabe liegt in /$1.installer-default")"
      fi
    elif (( ${#entries[@]} )); then
      mv -- "${entries[@]}" "$dst"/
    fi
  fi
  mkdir -p "$src"
  printf '%-28s %-20s none %s 0 0\n' "/programs/$1" "/$1" "$BIND_OPTS" >> "$FSTAB"
  if [[ $how == kept ]]; then
    echo "$(t "Bind mount" "Eingebunden"): /programs/$1 -> /$1"
  else
    echo "$(t Moved Verschoben): /$1 -> /programs/$1"
  fi
}

# show every command from here on
PS4='>>> '
set -x
# keep an existing backup (step 2 has already saved the installer's fstab)
[[ -e "$FSTAB.bak-partitioning" ]] || cp -a "$FSTAB" "$FSTAB.bak-partitioning"
echo "$MARKER" >> "$FSTAB"

move_dir var/lib/flatpak

if [[ -x "$ROOT_MNT/usr/bin/snap" ]]; then
  move_dir snap
  move_dir var/lib/snapd
  move_dir var/snap
else
  echo "$(t "snap is not installed in the target system - skipped." "snap ist im Zielsystem nicht installiert - übersprungen.")"
fi

{ set +x; } 2>/dev/null
echo
echo "$(t "New fstab entries:" "Neue fstab-Einträge:")"
awk -v m="$MARKER" '$0 == m {f=1} f' "$FSTAB"
echo
echo "$(t "Done (backup: /etc/fstab.bak-partitioning)." "Fertig (Sicherung: /etc/fstab.bak-partitioning).")"
if [[ -z "$TARGET_MOUNTED" ]]; then
  echo "$(t "Log" "Protokoll"): /var/log/partitioning.log"
  echo "$(t "You can reboot now." "Jetzt kann neu gestartet werden.")"
  cp "$PARTITIONING_LOG" "$ROOT_MNT/var/log/partitioning.log" 2>/dev/null || true
fi
exit 0
