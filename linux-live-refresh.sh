#!/bin/bash
# linux-live-refresh.sh - reinstall over an existing LVM installation WITHOUT touching /home.
# Run in the live environment BEFORE starting the installer.
#
# What it does:
#   - finds the old installation in a volume group (root = the LV with etc/fstab) and reads
#     its fstab to know which volumes are /, /home, /programs, swap and /boot/efi
#   - optionally saves important system data that is not in /home (network connections,
#     Bluetooth pairings, SSH host keys, ...) into /home/.partitioning-refresh/<date>/
#   - keeps the existing partitions and logical volumes (or recreates root/swap/programs
#     with new sizes on request) - the home volume is NEVER formatted, removed or resized
#   - keeps or formats /programs (asked)
#   - formats root and swap and, for expert-mode installers, mounts everything under /target
#
# Usage:  sudo ./linux-live-refresh.sh [VG]
# Non-interactive (used by the wizard): ASSUME_YES=1 plus
#   KEEP_PROGRAMS=yes|no   KEEP_LAYOUT=yes|no (no: ROOT_SIZE, SWAP_SIZE, PROGRAMS_SIZE)
#   BACKUP_ITEMS="network bluetooth ..." (empty string = no backup, see backup-items.sh)
#   MOUNT_TARGET=0|1 (default: auto, 1 if the live-installer is present)
#   INFO_ONLY=1 only prints what was found (KEY=value) and changes nothing
# shellcheck disable=SC2005,SC1111,SC2015  # echo "$(t ...)" adds the newline; German quotes are text
set -euo pipefail
shopt -s nullglob

DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=lang.sh
source "$DIR/lang.sh"
[[ "${INFO_ONLY:-}" == 1 ]] || start_log "$@"
# shellcheck source=backup-items.sh
source "$DIR/backup-items.sh"

VG="${1:-${VG:-}}"
TARGET="${TARGET:-/target}"
STATE=/tmp/partitioning-state
OLD=/media/partitioning-oldroot
HOMEMNT=/media/partitioning-home
if [[ -z "${MOUNT_TARGET:-}" ]]; then
  if command -v live-installer >/dev/null || [[ -d /usr/lib/live-installer ]]; then MOUNT_TARGET=1; else MOUNT_TARGET=0; fi
fi

die() { echo "$(t ERROR FEHLER): $*" >&2; exit 1; }
real() { readlink -f "$1"; }

ask_yes_no() {   # ask_yes_no <question> <default y|n>  -> 0 for yes
  local a
  read -r -p "$1 [$( [[ $2 == y ]] && t "Y/n" "J/n" || t "y/N" "j/N" )] " a
  a="${a:-$2}"
  [[ "$a" =~ ^[yYjJ] ]]
}

[[ $EUID -eq 0 ]] || die "$(t "Please run as root (sudo $0)." "Bitte als root ausführen (sudo $0).")"
command -v vgs >/dev/null || die "$(t "LVM tools not found." "LVM-Werkzeuge nicht gefunden.")"
if [[ $MOUNT_TARGET == 1 ]] && mountpoint -q "$TARGET"; then
  die "$(t "$TARGET is already mounted. Unmount it first (umount -R $TARGET)." "$TARGET ist bereits eingehängt. Bitte zuerst aushängen (umount -R $TARGET).")"
fi

# --- volume group ---
mapfile -t all_vgs < <(vgs --noheadings -o vg_name 2>/dev/null | tr -d ' ')
if [[ -z "$VG" ]]; then
  (( ${#all_vgs[@]} == 1 )) || die "$(t "Several or no volume groups found (${all_vgs[*]:-none}). Usage: $0 <VG>" "Mehrere oder keine Volume-Gruppen gefunden (${all_vgs[*]:-keine}). Aufruf: $0 <VG>")"
  VG="${all_vgs[0]}"
fi
vgs "$VG" >/dev/null 2>&1 || die "$(t "Volume group '$VG' not found." "Volume-Gruppe '$VG' nicht gefunden.")"
vgchange -ay "$VG" >/dev/null

mounted=()
# shellcheck disable=SC2329  # called via trap
cleanup() {
  for (( i=${#mounted[@]}-1; i>=0; i-- )); do umount "${mounted[i]}" 2>/dev/null || true; done
}
trap cleanup EXIT

# --- find the old root: an LV with etc/fstab and usr/ ---
root_dev=""
mkdir -p "$OLD"
while read -r lv; do
  fstype=$(blkid -s TYPE -o value "$lv" 2>/dev/null || true)
  [[ "$fstype" =~ ^(ext[234]|xfs|btrfs)$ ]] || continue
  mount -o ro "$lv" "$OLD" 2>/dev/null || continue
  if [[ -f "$OLD/etc/fstab" && -d "$OLD/usr/bin" ]]; then
    root_dev="$lv"; mounted+=("$OLD"); break
  fi
  umount "$OLD"
done < <(lvs --noheadings -o lv_path "$VG" | tr -d ' ')
[[ -n "$root_dev" ]] || die "$(t "No installed system found in VG '$VG'." "Kein installiertes System in der VG '$VG' gefunden.")"
old_name=$(sed -n 's/^PRETTY_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$OLD/etc/os-release" 2>/dev/null | head -n1)
old_name="${old_name:-?}"

# --- read the old fstab ---
home_dev="" prog_dev="" swap_dev="" esp_dev=""
# all other entries (data disks, NFS, ...) are carried over into the new fstab unchanged
EXTRA_FSTAB=/tmp/partitioning-fstab-extra
: > "$EXTRA_FSTAB"
while read -r line; do
  read -r spec mnt fstype _ <<< "$line"
  [[ -z "$spec" || "$spec" == \#* ]] && continue
  case "$mnt" in
    /|/home|/programs|/boot/efi) ;;
    *) [[ "$fstype" == swap || "$mnt" == /programs/* ]] || echo "$line" >> "$EXTRA_FSTAB" ;;
  esac
  dev=$(findfs "$spec" 2>/dev/null || true)
  [[ -z "$dev" && -b "$spec" ]] && dev="$spec"
  [[ -n "$dev" ]] || continue
  case "$mnt" in
    /home)     home_dev="$dev" ;;
    /programs) prog_dev="$dev" ;;
    /boot/efi) esp_dev="$dev" ;;
  esac
  [[ "$fstype" == swap ]] && swap_dev="$dev"
done < "$OLD/etc/fstab"
# the old fstab keeps the mount options (e.g. noatime) for linux-live-target.sh
cp "$OLD/etc/fstab" /tmp/partitioning-fstab-old
# bind mounts of the old installation into /programs are recreated by linux-live-target.sh
sed -i '/[[:space:]]bind[,[:space:]]/d; /,bind[,[:space:]]/d' "$EXTRA_FSTAB"

[[ -n "$home_dev" ]] || die "$(t "The old system has no separate /home volume - a refresh would delete the user data. Aborted." "Das alte System hat kein eigenes /home-Volume - ein Auffrischen würde die Benutzerdaten löschen. Abgebrochen.")"
[[ "$(real "$home_dev")" != "$(real "$root_dev")" ]] || die "$(t "/home and / are the same volume. Aborted." "/home und / sind dasselbe Volume. Abgebrochen.")"
if [[ -z "$swap_dev" ]]; then   # swap may be configured differently, take a swap LV of the VG
  while read -r lv; do
    [[ "$(blkid -s TYPE -o value "$lv" 2>/dev/null || true)" == swap ]] && { swap_dev="$lv"; break; }
  done < <(lvs --noheadings -o lv_path "$VG" | tr -d ' ')
fi
if [[ -z "$esp_dev" && -d /sys/firmware/efi ]]; then
  esp_dev=$(lsblk -pnro NAME,PARTTYPE | awk 'tolower($2) == "c12a7328-f81f-11d2-ba4b-00a0c93ec93b" {print $1; exit}')
fi

# the home volume must never be touched: every destructive command goes through this check
HOME_REAL="$(real "$home_dev")"
not_home() {
  [[ "$(real "$1")" != "$HOME_REAL" ]] || die "$(t "INTERNAL SAFETY STOP: $1 is the home volume." "INTERNER SICHERHEITSSTOPP: $1 ist das home-Volume.")"
}

lv_of() { lvs --noheadings -o lv_path "$1" 2>/dev/null | tr -d ' '; }   # device -> /dev/VG/LV (empty if no LV)
in_vg() { [[ "$(lvs --noheadings -o vg_name "$1" 2>/dev/null | tr -d ' ')" == "$VG" ]]; }   # LV belongs to the chosen VG
lv_size() { lvs --noheadings --units g -o lv_size "$1" 2>/dev/null | tr -d ' '; }
old_users=$(awk -F: '$3 >= 1000 && $3 < 60000 {printf "%s(%s) ", $1, $3}' "$OLD/etc/passwd")
old_hostname=$(head -n1 "$OLD/etc/hostname" 2>/dev/null | tr -d '[:space:]')
old_user_ids=$(awk -F: '$3 >= 1000 && $3 < 60000 {printf "%s:%s:%s:%s ", $1, $3, $4, $6}' "$OLD/etc/passwd")

# INFO_ONLY=1: print what was found (for the wizard) and stop without changes
if [[ "${INFO_ONLY:-}" == 1 ]]; then
  printf 'OLD_NAME=%s\nVG=%s\nROOT=%s %s\nHOME=%s %s\nPROGRAMS=%s %s\nSWAP=%s %s\nESP=%s\nUSERS=%s\nHOSTNAME=%s\nFREE=%s\n' \
    "$old_name" "$VG" "$root_dev" "$(lv_size "$root_dev")" "$home_dev" "$(lv_size "$home_dev")" \
    "$prog_dev" "$([[ -n "$prog_dev" ]] && lv_size "$prog_dev")" "$swap_dev" "$([[ -n "$swap_dev" ]] && lv_size "$swap_dev")" \
    "$esp_dev" "$old_users" "$old_hostname" "$(vgs --noheadings --units g -o vg_free "$VG" | tr -d ' ')"
  exit 0
fi

echo
echo "$(t "Old installation" "Alte Installation"): $old_name  (VG $VG)"
printf '  %-10s %-28s %s\n' / "$root_dev" "$(lv_size "$root_dev")"
printf '  %-10s %-28s %s  <- %s\n' /home "$home_dev" "$(lv_size "$home_dev")" "$(t "will NOT be touched" "wird NICHT angefasst")"
[[ -n "$prog_dev" ]] && printf '  %-10s %-28s %s\n' /programs "$prog_dev" "$(lv_size "$prog_dev")"
[[ -n "$swap_dev" ]] && printf '  %-10s %-28s %s\n' swap "$swap_dev" "$(lv_size "$swap_dev")"
[[ -n "$esp_dev" ]] && printf '  %-10s %-28s %s\n' /boot/efi "$esp_dev" "$(t "(kept, not formatted)" "(bleibt, wird nicht formatiert)")"
echo "  $(t "Users" "Benutzer"): $old_users"
echo "  $(t "Computer name" "Rechnername"): ${old_hostname:--}"
echo "  $(t "Free in VG" "Frei in der VG"): $(vgs --noheadings --units g -o vg_free "$VG" | tr -d ' ')"
echo

# --- questions ---
keep_programs=no
if [[ -n "$prog_dev" ]]; then
  case "${KEEP_PROGRAMS:-ask}" in
    yes|no) keep_programs="$KEEP_PROGRAMS" ;;
    *) ask_yes_no "$(t "Keep the content of /programs (flatpak/snap)?" "Inhalt von /programs (flatpak/snap) behalten?")" y && keep_programs=yes ;;
  esac
fi

keep_layout=yes
case "${KEEP_LAYOUT:-ask}" in
  yes|no) keep_layout="$KEEP_LAYOUT" ;;
  *) ask_yes_no "$(t "Keep the partitions and volume sizes?" "Partitionen und Volume-Größen beibehalten?")" y || keep_layout=no ;;
esac
if [[ $keep_layout == no ]]; then
  [[ -n "$(lv_of "$root_dev")" ]] || die "$(t "/ is not a logical volume - sizes cannot be changed." "/ ist kein logisches Volume - Größen können nicht geändert werden.")"
  if [[ -z "${ROOT_SIZE:-}" ]]; then read -r -p "$(t "New size of / (e.g. 40G): " "Neue Größe von / (z. B. 40G): ")" ROOT_SIZE; fi
  if [[ -z "${SWAP_SIZE:-}" ]]; then read -r -p "$(t "New size of swap (e.g. 1G, 0 = none): " "Neue Größe des Swap (z. B. 1G, 0 = keiner): ")" SWAP_SIZE; fi
  if [[ $keep_programs == no && -n "$prog_dev" ]] && ! in_vg "$prog_dev"; then
    PROGRAMS_SIZE=0   # /programs in another VG keeps its size
  elif [[ $keep_programs == no && -z "${PROGRAMS_SIZE:-}" ]]; then
    read -r -p "$(t "Size of /programs (0 = none): " "Größe von /programs (0 = keins): ")" PROGRAMS_SIZE
  fi
  PROGRAMS_SIZE="${PROGRAMS_SIZE:-0}"
  for s in "$ROOT_SIZE" "$SWAP_SIZE" "$PROGRAMS_SIZE"; do
    numfmt --from=iec "$s" >/dev/null 2>&1 || die "$(t "Invalid size: $s" "Ungültige Größe: $s")"
  done
  # space check: free + volumes that get recreated
  avail=$(vgs --noheadings --units b --nosuffix -o vg_free "$VG" | tr -d ' ')
  for d in "$root_dev" "$swap_dev" "$([[ $keep_programs == no ]] && echo "$prog_dev" || true)"; do
    [[ -n "$d" && -n "$(lv_of "$d")" ]] && in_vg "$d" && avail=$(( avail + $(lvs --noheadings --units b --nosuffix -o lv_size "$d" | tr -d ' ') ))
  done
  need=$(( $(numfmt --from=iec "$ROOT_SIZE") + $(numfmt --from=iec "$SWAP_SIZE") + $(numfmt --from=iec "$PROGRAMS_SIZE") ))
  (( need <= avail )) || die "$(t "Not enough space: $(numfmt --to=iec "$avail") available (without /home), $(numfmt --to=iec "$need") needed." "Nicht genug Platz: $(numfmt --to=iec "$avail") verfügbar (ohne /home), $(numfmt --to=iec "$need") nötig.")"
fi

if [[ -z "${BACKUP_ITEMS+x}" ]]; then
  if ask_yes_no "$(t "Save system data that is not in /home (network, Bluetooth, SSH keys, ...) to /home/.partitioning-refresh?" "Systemdaten außerhalb von /home (Netzwerk, Bluetooth, SSH-Schlüssel, ...) nach /home/.partitioning-refresh sichern?")" y; then
    BACKUP_ITEMS="$BACKUP_DEFAULT"
  else
    BACKUP_ITEMS=""
  fi
fi

# --- summary and confirmation ---
echo
echo "$(t "Plan" "Plan"):"
echo "  - $(t "/home ($home_dev) stays untouched" "/home ($home_dev) bleibt unverändert")"
[[ -n "$BACKUP_ITEMS" ]] && echo "  - $(t "backup to" "Sicherung nach") /home/.partitioning-refresh/: $BACKUP_ITEMS"
if [[ $keep_layout == yes ]]; then
  echo "  - $(t "format / ($root_dev)" "/ formatieren ($root_dev)")"
  [[ -n "$swap_dev" ]] && echo "  - $(t "recreate swap ($swap_dev)" "Swap neu anlegen ($swap_dev)")"
else
  echo "  - $(t "recreate / ($ROOT_SIZE), swap ($SWAP_SIZE)" "/ ($ROOT_SIZE) und Swap ($SWAP_SIZE) neu anlegen")$([[ $keep_programs == no ]] && echo ", programs ($PROGRAMS_SIZE)")"
fi
if [[ -n "$prog_dev" ]]; then
  [[ $keep_programs == yes ]] && echo "  - $(t "keep /programs" "/programs behalten")" || { [[ $keep_layout == yes ]] && echo "  - $(t "format /programs" "/programs formatieren")"; }
fi
if [[ -s "$EXTRA_FSTAB" ]]; then
  echo "  - $(t "carry over these fstab entries unchanged (volumes are not touched):" "diese fstab-Einträge unverändert übernehmen (die Volumes werden nicht angefasst):")"
  sed 's/^/      /' "$EXTRA_FSTAB"
fi
[[ $MOUNT_TARGET == 1 ]] && echo "  - $(t "mount everything under $TARGET (expert mode)" "alles unter $TARGET einhängen (Expertenmodus)")"
echo
echo "$(t "ALL DATA ON / (and the other volumes listed above) WILL BE LOST." "ALLE DATEN AUF / (und den oben genannten Volumes) GEHEN VERLOREN.")"
if [[ "${ASSUME_YES:-}" == 1 ]]; then
  echo "$(t "Confirmed via ASSUME_YES=1." "Bestätigt über ASSUME_YES=1.")"
else
  read -r -p "$(t "Type YES to continue: " "Zum Fortfahren YES eingeben: ")" answer
  [[ "$answer" == "YES" ]] || die "$(t "Aborted." "Abgebrochen.")"
fi

PS4='>>> '
set -x

# --- 1. backup into the home volume (mounted read-write, never formatted) ---
backup_rel=""
if [[ -n "$BACKUP_ITEMS" ]]; then
  mkdir -p "$HOMEMNT"
  mount "$home_dev" "$HOMEMNT"
  mounted+=("$HOMEMNT")
  backup_rel=".partitioning-refresh/$(date +%Y-%m-%d_%H%M%S)"
  bdir="$HOMEMNT/$backup_rel"
  mkdir -p "$bdir"
  chmod 700 "$HOMEMNT/.partitioning-refresh"
  for id in $BACKUP_ITEMS; do
    if [[ $id == packages ]]; then
      dpkg --admindir="$OLD/var/lib/dpkg" --get-selections > "$bdir/dpkg-selections.txt" 2>/dev/null || true
      # manually installed = installed packages that apt does not mark as automatically installed
      awk '$2 == "install" {sub(/:.*/, "", $1); print $1}' "$bdir/dpkg-selections.txt" | sort -u > "$bdir/.installed"
      awk '/^Package:/ {p=$2} /^Auto-Installed: 1/ {print p}' "$OLD/var/lib/apt/extended_states" 2>/dev/null | sort -u > "$bdir/.auto" || true
      comm -23 "$bdir/.installed" "$bdir/.auto" > "$bdir/apt-manual-guess.txt"
      rm -f "$bdir/.installed" "$bdir/.auto"
      ls "$OLD/var/lib/flatpak/app" > "$bdir/flatpak-system-apps.txt" 2>/dev/null || true
      if [[ -n "$prog_dev" ]]; then
        mkdir -p /media/partitioning-oldprog
        if mount -o ro "$prog_dev" /media/partitioning-oldprog; then
          ls /media/partitioning-oldprog/var/lib/flatpak/app >> "$bdir/flatpak-system-apps.txt" 2>/dev/null || true
          ls /media/partitioning-oldprog/snap >> "$bdir/snaps.txt" 2>/dev/null || true
          umount /media/partitioning-oldprog
        fi
      fi
      ls "$OLD/snap" > "$bdir/snaps.txt" 2>/dev/null || true
      awk -F: '$3 >= 1000 && $3 < 60000' "$OLD/etc/passwd" > "$bdir/users-passwd.txt"
      cp "$OLD/etc/fstab" "$bdir/fstab.old"
      continue
    fi
    paths=()
    # read the patterns without glob expansion; they are expanded below, inside $OLD
    # (an unquoted $(item_field ...) expanded them in the current directory, where
    # nullglob dropped them: netplan connections and SSH host keys were never saved)
    read -ra patterns <<< "$(item_field "$id" 3)"
    for p in "${patterns[@]}"; do
      for m in "$OLD"/$p; do paths+=("${m#"$OLD"/}"); done
    done
    (( ${#paths[@]} )) || continue
    tar -C "$OLD" --numeric-owner -czpf "$bdir/$id.tar.gz" "${paths[@]}" || echo "WARNING: $id"
  done
  echo "$old_name" > "$bdir/source-system.txt"
  cp "$PARTITIONING_LOG" "$bdir/partitioning.log" 2>/dev/null || true   # completed by step 2
  umount "$HOMEMNT"; unset 'mounted[${#mounted[@]}-1]'
fi
umount "$OLD"; unset 'mounted[${#mounted[@]}-1]'

# --- 2. volumes ---
new_root="$root_dev" new_swap="$swap_dev" new_prog=""
[[ $keep_programs == yes ]] && new_prog="$prog_dev"
if [[ $keep_layout == no ]]; then
  for d in "$root_dev" "$swap_dev" "$([[ $keep_programs == no ]] && in_vg "$prog_dev" && echo "$prog_dev" || true)"; do
    [[ -n "$d" && -n "$(lv_of "$d")" ]] && in_vg "$d" || continue
    not_home "$d"
    swapoff "$d" 2>/dev/null || true
    lvremove -y "$(lv_of "$d")"
  done
  not_home "/dev/$VG/root"
  lvcreate -W y -y -L "$ROOT_SIZE" -n root "$VG"; new_root="/dev/$VG/root"
  if (( $(numfmt --from=iec "$SWAP_SIZE") > 0 )); then
    lvcreate -W y -y -L "$SWAP_SIZE" -n swap "$VG"; new_swap="/dev/$VG/swap"
  else
    new_swap=""
  fi
  if [[ $keep_programs == no && -n "$prog_dev" ]] && ! in_vg "$prog_dev"; then
    # /programs lives in another VG: keep the volume, only format it
    not_home "$prog_dev"
    mkfs.ext4 -F -L programs "$prog_dev"
    new_prog="$prog_dev"
  elif [[ $keep_programs == no ]] && (( $(numfmt --from=iec "$PROGRAMS_SIZE") > 0 )); then
    lvcreate -W y -y -L "$PROGRAMS_SIZE" -n programs "$VG"; new_prog="/dev/$VG/programs"
    mkfs.ext4 -F -L programs "$new_prog"
  fi
elif [[ -n "$prog_dev" && $keep_programs == no ]]; then
  not_home "$prog_dev"
  mkfs.ext4 -F -L programs "$prog_dev"
  new_prog="$prog_dev"
fi

not_home "$new_root"
mkfs.ext4 -F -L root "$new_root"
if [[ -n "$new_swap" ]]; then
  not_home "$new_swap"
  swapoff "$new_swap" 2>/dev/null || true
  mkswap -L swap "$new_swap"
fi

# --- 3. mount under /target (expert-mode installers) ---
if [[ $MOUNT_TARGET == 1 ]]; then
  mkdir -p "$TARGET"
  mount "$new_root" "$TARGET"
  mkdir -p "$TARGET/home"
  mount "$home_dev" "$TARGET/home"
  if [[ -n "$new_prog" ]]; then
    mkdir -p "$TARGET/programs"
    mount "$new_prog" "$TARGET/programs"
  fi
  if [[ -n "$esp_dev" ]]; then
    mkdir -p "$TARGET/boot/efi"
    mount "$esp_dev" "$TARGET/boot/efi"
  fi
fi
mounted=()   # keep /target mounted for the installer

# --- 4. state for linux-live-target.sh ---
cat > "$STATE" <<EOF
VG=$VG
MODE=refresh
MOUNT_TARGET=$MOUNT_TARGET
HOME_DEV=$home_dev
SWAP_DEV=$new_swap
BACKUP_DIR=$backup_rel
OLD_USERS=$old_users
OLD_HOSTNAME=$old_hostname
OLD_USER_IDS=$old_user_ids
EOF
{ set +x; } 2>/dev/null

echo
lvs "$VG" || true
echo
if [[ $MOUNT_TARGET == 1 ]]; then
  echo "$(t "Done. Everything is mounted under $TARGET." "Fertig. Alles ist unter $TARGET eingehängt.")"
  echo "$(t "Next: start the installer (sudo live-installer-expert-mode), choose manual partitioning and click \"Expert mode\" on the partitioning page. When it pauses, run step 2 of the wizard (or sudo $DIR/linux-live-target.sh)." "Weiter: Installer starten (sudo live-installer-expert-mode), die manuelle Partitionierung wählen und auf der Seite Partitionierung auf „Expertenmodus“ klicken. Wenn er anhält, Schritt 2 im Assistenten ausführen (oder sudo $DIR/linux-live-target.sh).")"
else
  echo "$(t "Done. In the installer assign the volumes and do NOT format /home ($home_dev)!" "Fertig. Im Installer die Volumes zuordnen und /home ($home_dev) auf KEINEN Fall formatieren!")"
fi
echo "$(t "Create the user with the SAME user name as before, so the existing home folder is used:" "Den Benutzer mit dem GLEICHEN Benutzernamen wie vorher anlegen, damit der vorhandene Home-Ordner genutzt wird:") $old_users"
[[ -n "$old_hostname" ]] && echo "$(t "Computer name of the old system (enter it in the installer to keep it):" "Rechnername des alten Systems (im Installer eintragen, um ihn zu behalten):") $old_hostname"
exit 0
