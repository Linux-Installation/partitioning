#!/bin/bash
# shellcheck disable=SC2034  # variables are used by the scripts that source this file
# backup-items.sh - what linux-live-refresh.sh can save from the old system and
# linux-live-target.sh can restore into the new one (sourced, not executed; needs lang.sh).
#
# Format: id|restorable(1/0)|paths relative to / (space separated, globs allowed)
# Restorable items are copied back into the new system on request; the others are
# kept for reference only (e.g. the old /etc), because restoring them blindly could
# break the new release.
# shellcheck disable=SC2034  # variables are used by the scripts that source this file
BACKUP_ITEMS_DEF=(
  "network|1|etc/NetworkManager/system-connections etc/netplan/90-NM-*"
  "bluetooth|1|var/lib/bluetooth"
  "ssh-hostkeys|1|etc/ssh/ssh_host_*"
  "printers|1|etc/cups/printers.conf etc/cups/ppd"
  "crontabs|1|var/spool/cron/crontabs"
  "root-home|1|root"
  "usr-local|1|usr/local"
  "opt|1|opt"
  "apt-sources|0|etc/apt/sources.list etc/apt/sources.list.d etc/apt/keyrings etc/apt/trusted.gpg.d"
  "etc|0|etc"
  "packages|0|"
)
# default selections

BACKUP_DEFAULT="network bluetooth ssh-hostkeys printers crontabs root-home usr-local opt apt-sources etc packages"
RESTORE_DEFAULT="network bluetooth ssh-hostkeys printers crontabs"

item_label() {
  case "$1" in
    network)      t "Network connections incl. Wi-Fi/VPN passwords" "Netzwerkverbindungen inkl. WLAN-/VPN-Passwörter" ;;
    bluetooth)    t "Bluetooth pairings" "Bluetooth-Kopplungen" ;;
    ssh-hostkeys) t "SSH host keys (no 'host key changed' warnings)" "SSH-Hostschlüssel (keine Warnung 'host key changed')" ;;
    printers)     t "Printers (CUPS)" "Drucker (CUPS)" ;;
    crontabs)     t "User crontabs" "Crontabs der Benutzer" ;;
    root-home)    t "Home of root (/root)" "Home von root (/root)" ;;
    usr-local)    t "Self-installed software (/usr/local)" "Selbst installierte Software (/usr/local)" ;;
    opt)          t "Software in /opt" "Software in /opt" ;;
    apt-sources)  t "APT sources and keys (reference only)" "APT-Quellen und Schlüssel (nur zum Nachschlagen)" ;;
    etc)          t "Complete /etc (reference only)" "Komplettes /etc (nur zum Nachschlagen)" ;;
    packages)     t "Lists of installed packages, flatpaks, snaps" "Listen installierter Pakete, Flatpaks, Snaps" ;;
    *)            echo "$1" ;;
  esac
}

item_field() {   # item_field <id> <2=restorable|3=paths>
  local e
  for e in "${BACKUP_ITEMS_DEF[@]}"; do
    [[ "${e%%|*}" == "$1" ]] && { cut -d'|' -f"$2" <<< "$e"; return; }
  done
}
