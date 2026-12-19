#!/bin/bash
# partitioning-wizard.sh - graphical front end for linux-live-1.sh, linux-live-2.sh
# and linux-live-target.sh.
# Double-click it (or Partitioning-Wizard.desktop): it opens a terminal that shows
# every command, and asks all questions in dialog windows (zenity).
# The language follows the live system (German or English) and can be changed in the menu.

# shellcheck disable=SC2005,SC1111,SC2015  # echo "$(t ...)" adds the newline; German quotes are text
DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
# shellcheck source=lang.sh
source "$DIR/lang.sh"
# shellcheck source=backup-items.sh
source "$DIR/backup-items.sh"
title() { echo "$(t "Partitioning Wizard" "Partitionierungs-Assistent") $PARTITIONING_VERSION"; }

# --- 1. make sure we run inside a terminal, so the user sees what happens ---
if [[ ! -t 1 && -z "${WIZARD_IN_TERMINAL:-}" ]]; then
  export WIZARD_IN_TERMINAL=1
  self="$(readlink -f "$0")"
  log=/tmp/partitioning-wizard.log
  : > "$log"
  # try the terminals one after another; no exec, so a failing one falls through
  # (no --title: newer gnome-terminal versions reject it)
  for term in gnome-terminal xfce4-terminal mate-terminal konsole x-terminal-emulator xterm; do
    command -v "$term" >/dev/null || continue
    echo "trying $term" >> "$log"
    case "$term" in
      gnome-terminal)               gnome-terminal -- "$self" >> "$log" 2>&1 ;;
      xfce4-terminal|mate-terminal) "$term" -x "$self" >> "$log" 2>&1 ;;
      *)                            "$term" -e "$self" >> "$log" 2>&1 ;;
    esac && exit 0
  done
  zenity --error --title="$(title)" \
    --text="$(t "Could not open a terminal window." "Es konnte kein Terminalfenster geöffnet werden.")\n$(t Details Details): $log" 2>/dev/null
  exit 1
fi

finish() {
  echo
  read -r -p "$(t "Press Enter to close this window ..." "Enter drücken, um dieses Fenster zu schließen ...")" _
  exit "${1:-0}"
}

if ! command -v zenity >/dev/null; then
  t "zenity is not installed. Use the scripts directly instead:" "zenity ist nicht installiert. Bitte die Skripte direkt aufrufen:"; echo
  echo "  sudo $DIR/linux-live-1.sh /dev/<disk|partition>"
  echo "  sudo $DIR/linux-live-2.sh"
  echo "  sudo $DIR/linux-live-target.sh"
  finish 1
fi

# zenity with translated buttons (zenity itself follows the system language, which is
# English on iVentoy live systems). Labels given by the caller win.
z() {
  local labels=() a has_ok=0 has_cancel=0 kind=""
  for a in "$@"; do
    case "$a" in
      --ok-label=*)     has_ok=1 ;;
      --cancel-label=*) has_cancel=1 ;;
      --question)       kind=question ;;
      --list|--entry)   kind=choice ;;
      --info|--error|--warning) kind=message ;;
    esac
  done
  case "$kind" in
    question)
      (( has_ok ))     || labels+=(--ok-label="$(t Yes Ja)")
      (( has_cancel )) || labels+=(--cancel-label="$(t No Nein)") ;;
    choice)
      (( has_ok ))     || labels+=(--ok-label="$(t OK OK)")
      (( has_cancel )) || labels+=(--cancel-label="$(t Cancel Abbrechen)") ;;
    message)
      (( has_ok ))     || labels+=(--ok-label="$(t OK OK)") ;;
  esac
  zenity --title="$(title)" --width=560 "${labels[@]}" "$@" 2>/dev/null
}

# --- keyboard layout of the live session follows the language (KEYBOARD_AUTO=0 in settings.conf disables it) ---
keyboard_auto="$(sed -n 's/^[[:space:]]*KEYBOARD_AUTO[[:space:]]*=[[:space:]]*\([01]\).*/\1/p' "$DIR/settings.conf" 2>/dev/null | tail -n1)"
orig_layout="$(setxkbmap -query 2>/dev/null | awk '/^layout:/ {print $2}')"
set_keyboard() {   # set_keyboard <layout>
  [[ "${keyboard_auto:-1}" == 0 || -z "$1" ]] && return 0
  echo "$(t "Keyboard layout" "Tastaturlayout"): $1"
  setxkbmap "$1" 2>/dev/null || true
  # Cinnamon/MATE/GNOME keep their own setting and may reset setxkbmap
  gsettings set org.gnome.libgnomekbd.keyboard layouts "['$1']" 2>/dev/null || true
  gsettings set org.gnome.desktop.input-sources sources "[('xkb', '$1')]" 2>/dev/null || true
}
apply_keyboard() {
  if [[ $PARTITIONING_LANG == de ]]; then
    set_keyboard de
  elif [[ -n "$orig_layout" && "$orig_layout" != de ]]; then
    set_keyboard "$orig_layout"
  else
    set_keyboard us
  fi
}
apply_keyboard

# Shows the command, runs it, and reports the result in a dialog
run_step() {
  {
    echo
    echo "=================================================================="
    echo "$(t Running Ausführen): $*"
    echo "=================================================================="
  } | tee -a "$PARTITIONING_LOG"
  "$@"
  local rc=$?
  echo "===== $(t "exit code" "Exit-Code") $rc" >> "$PARTITIONING_LOG" 2>/dev/null
  echo
  if (( rc == 0 )); then
    z --info --text="$(t "Finished successfully." "Erfolgreich abgeschlossen.")\n\n$(t "Details are shown in the terminal window." "Details stehen im Terminalfenster.")"
  else
    z --error --text="$(t "Failed (exit code $rc)." "Fehlgeschlagen (Exit-Code $rc).")\n\n$(t "The error message is shown in the terminal window." "Die Fehlermeldung steht im Terminalfenster.")"
  fi
  return $rc
}

# --- start the Linux Mint / LMDE live-installer in expert mode ---
# live-installer --expert-mode (wrapper live-installer-expert-mode) shows an "Expert mode"
# button on the partitioning page, so the LVM question is not needed.
installer_cmd() {
  if command -v live-installer-expert-mode >/dev/null; then echo live-installer-expert-mode
  elif command -v live-installer >/dev/null; then echo "live-installer --expert-mode"
  fi
}
start_installer() {
  if pgrep -x live-installer >/dev/null; then
    z --info --text="$(t "The installer is already running." "Der Installer läuft bereits.")"
    return 0
  fi
  local cmd; cmd="$(installer_cmd)"
  [[ -n "$cmd" ]] || return 1
  echo "$(t Starting Starte): sudo $cmd"
  # own session, so the installer keeps running when this window is closed
  # shellcheck disable=SC2086  # cmd may contain an option
  setsid sudo $cmd > /tmp/partitioning-installer-start.log 2>&1 < /dev/null &
  sleep 3
  if ! pgrep -x live-installer >/dev/null; then
    z --error --text="$(t "The installer did not start." "Der Installer ist nicht gestartet.")\n\n$(t Details Details): /tmp/partitioning-installer-start.log\n\n$(tail -n 5 /tmp/partitioning-installer-start.log 2>/dev/null)"
    return 1
  fi
}
# offer_installer <text>: shows the next steps and offers to start the installer right away
offer_installer() {
  local hint
  hint="$1\n\n$(t "Started from here, the installer shows the <b>Expert mode</b> button at the bottom left of the partitioning page; otherwise select the LVM partition, click Edit and answer Yes." "Von hier gestartet, zeigt der Installer auf der Seite Partitionierung unten links den Knopf <b>Expertenmodus</b>; sonst die LVM-Partition auswählen, Bearbeiten klicken und mit Ja antworten.")"
  if [[ -n "$(installer_cmd)" ]] && ! pgrep -x live-installer >/dev/null; then
    z --question --ok-label="$(t "Start installer (expert mode)" "Installer starten (Expertenmodus)")" \
      --cancel-label="$(t Later Später)" --text="$hint" && start_installer
  else
    z --info --text="$1"
  fi
  return 0
}

# --- 2. step 1: prepare disk ---
prepare_disk() {
  local firmware=BIOS
  [[ -d /sys/firmware/efi ]] && firmware=UEFI

  # list disks and partitions (no loop, cdrom, nbd, zram devices)
  local rows=() NAME TYPE SIZE FSTYPE MODEL
  while read -r line; do
    eval "$line"   # lsblk -P output: NAME="..." TYPE="..." ...
    [[ "$TYPE" == disk || "$TYPE" == part ]] || continue
    [[ "$SIZE" == 0B ]] && continue
    rows+=("$NAME" "$(t "$TYPE" "$([[ $TYPE == disk ]] && echo Platte || echo Partition)")" "$SIZE" "${FSTYPE:--}" "${MODEL:--}")
  done < <(lsblk -pPno NAME,TYPE,SIZE,FSTYPE,MODEL -e 7,11,43,252)

  (( ${#rows[@]} )) || { z --error --text="$(t "No disk found." "Keine Platte gefunden.")"; return 1; }

  local target
  target=$(z --list --height=400 \
    --text="$(t "Booted in <b>$firmware</b> mode.

Select a <b>whole disk</b> (it will be wiped and partitioned automatically)
or an <b>existing partition</b> (only LVM is created on it):" \
"Gestartet im <b>$firmware</b>-Modus.

Eine <b>ganze Platte</b> wählen (wird gelöscht und automatisch partitioniert)
oder eine <b>vorhandene Partition</b> (darauf wird nur LVM angelegt):")" \
    --column="$(t Device Gerät)" --column="$(t Type Typ)" --column="$(t Size Größe)" \
    --column="$(t Filesystem Dateisystem)" --column="$(t Model Modell)" \
    "${rows[@]}") || return 1
  [[ -n "$target" ]] || { z --error --text="$(t "Nothing selected." "Nichts ausgewählt.")"; return 1; }
  target="${target%%|*}"

  # size suggestions depend on the target size
  local bytes def_root def_prog
  bytes=$(lsblk -bdno SIZE "$target")
  if (( bytes < 100*1024**3 )); then def_root=20G; def_prog=0; else def_root=40G; def_prog=30G; fi

  local root prog swap home
  root=$(z --entry --text="$(t "Size of / (root):" "Größe von / (root):")" --entry-text="$def_root") || return 1
  prog=$(z --entry --text="$(t "Size of /programs (flatpak/snap).
Enter 0 for no programs volume:" "Größe von /programs (flatpak/snap).
0 eingeben für kein programs-Volume:")" --entry-text="$def_prog") || return 1
  swap=$(z --entry --text="$(t "Size of swap:
(for hibernation at least the RAM size)" "Größe des Swap:
(für den Ruhezustand mindestens so groß wie der RAM)")" --entry-text="1G") || return 1
  home=$(z --entry --text="$(t "Percent of the remaining free space for /home (1-100):
The rest stays free in the volume group as a reserve." "Prozent des restlichen freien Platzes für /home (1-100):
Der Rest bleibt als Reserve in der Volume-Gruppe frei.")" --entry-text="80") || return 1

  local layout=""
  if [[ "$(lsblk -dno TYPE "$target")" == disk ]]; then
    if [[ $firmware == UEFI ]]; then
      layout="$(t "New GPT partition table: EFI system partition (1G) + LVM" "Neue GPT-Partitionstabelle: EFI-Systempartition (1G) + LVM")\n"
    else
      layout="$(t "New GPT partition table: BIOS boot partition (2M) + LVM" "Neue GPT-Partitionstabelle: BIOS-Boot-Partition (2M) + LVM")\n"
    fi
  fi

  z --question --ok-label="$(t "Erase and continue" "Löschen und fortfahren")" --cancel-label="$(t Cancel Abbrechen)" \
    --text="<b>$(t "ALL DATA ON $target WILL BE LOST." "ALLE DATEN AUF $target GEHEN VERLOREN.")</b>\n\n${layout}root: $root\nprograms: $prog\nswap: $swap\nhome: ${home}% $(t "of the remaining space" "des restlichen Platzes")\n\n$(t "Continue?" "Fortfahren?")" \
    || { t "Cancelled." "Abgebrochen."; echo; return 1; }

  run_step sudo env PARTITIONING_LANG="$PARTITIONING_LANG" WIZARD=1 ASSUME_YES=1 \
    ROOT_SIZE="$root" PROGRAMS_SIZE="$prog" SWAP_SIZE="$swap" HOME_PERCENT="$home" \
    "$DIR/linux-live-1.sh" "$target" || return 1

  if mountpoint -q /target; then
    offer_installer "$(t "Everything is formatted and mounted under /target.

Next: start the installer, choose manual partitioning as installation type and click <b>Expert mode</b> on the partitioning page.

When the installer pauses and asks you to write /etc/fstab, run this wizard again and choose step 2. Then continue the installation." \
"Alles ist formatiert und unter /target eingehängt.

Weiter: den Installer starten, als Installationsart die manuelle Partitionierung wählen und auf der Seite Partitionierung auf <b>Expertenmodus</b> klicken.

Wenn der Installer anhält und verlangt, /etc/fstab zu schreiben, diesen Assistenten erneut starten und Schritt 2 wählen. Danach die Installation fortsetzen.")"
  elif (( $(numfmt --from=iec "$prog" 2>/dev/null || echo 1) == 0 )); then
    z --info --text="$(t "Next: start the installation (manual partitioning / \"Something else\").

No programs volume: after the installation you can reboot directly." \
"Weiter: die Installation starten (manuelle Partitionierung / „Etwas anderes“).

Kein programs-Volume: nach der Installation kann direkt neu gestartet werden.")"
  else
    z --info --text="$(t "Next: start the installation (manual partitioning / \"Something else\").

<b>After the installation do NOT reboot</b>, choose \"Continue testing\" and run this wizard again (step 2)." \
"Weiter: die Installation starten (manuelle Partitionierung / „Etwas anderes“).

<b>Nach der Installation NICHT neu starten</b>, sondern „Weiter testen“ wählen und diesen Assistenten erneut starten (Schritt 2).")"
  fi
}

# --- step 1b: refresh an existing installation (keeps /home) ---
refresh_install() {
  local vgs_list vg info
  mapfile -t vgs_list < <(sudo vgs --noheadings -o vg_name,vg_size 2>/dev/null | awk '{print $1; print $2}')
  (( ${#vgs_list[@]} )) || { z --error --text="$(t "No LVM volume group found." "Keine LVM-Volume-Gruppe gefunden.")"; return 1; }
  if (( ${#vgs_list[@]} == 2 )); then
    vg="${vgs_list[0]}"
  else
    vg=$(z --list --height=300 --text="$(t "Volume group of the old installation:" "Volume-Gruppe der alten Installation:")" \
      --column=VG --column="$(t Size Größe)" "${vgs_list[@]}") || return 1
    vg="${vg%%|*}"
  fi

  echo "$(t "Examining" "Untersuche") $vg ..."
  info=$(sudo env PARTITIONING_LANG="$PARTITIONING_LANG" INFO_ONLY=1 "$DIR/linux-live-refresh.sh" "$vg" 2>&1) \
    || { z --error --text="$(t "The old installation could not be examined:" "Die alte Installation konnte nicht untersucht werden:")\n\n$info"; return 1; }
  val() { sed -n "s/^$1=//p" <<< "$info" | head -n1; }
  local prog; prog="$(val PROGRAMS)"; prog="${prog%% *}"

  z --info --text="$(t "Found" "Gefunden"): <b>$(val OLD_NAME)</b>  (VG $vg)

/          $(val ROOT)
/home      $(val HOME)   <b>$(t "will NOT be touched" "wird NICHT angefasst")</b>
/programs  $(val PROGRAMS)
swap       $(val SWAP)
/boot/efi  $(val ESP)
$(t "Users" "Benutzer"): $(val USERS)
$(t "Computer name" "Rechnername"): $(val HOSTNAME)
$(t "Free in VG" "Frei in der VG"): $(val FREE)" || return 1

  local keep_programs=no keep_layout=yes root="" swap="" psize=""
  if [[ -n "$prog" ]]; then
    z --question --text="$(t "Keep the content of /programs (flatpak/snap)?" "Inhalt von /programs (flatpak/snap) behalten?")" && keep_programs=yes
  fi
  if ! z --question --text="$(t "Keep the partitions and volume sizes?\n\n(No: / and swap$([[ $keep_programs == no ]] && echo " and /programs") are recreated with new sizes; /home stays untouched.)" "Partitionen und Volume-Größen beibehalten?\n\n(Nein: / und Swap$([[ $keep_programs == no ]] && echo " und /programs") werden mit neuen Größen angelegt; /home bleibt unverändert.)")"; then
    keep_layout=no
    root=$(z --entry --text="$(t "New size of / (root):" "Neue Größe von / (root):")" --entry-text="40G") || return 1
    swap=$(z --entry --text="$(t "New size of swap (0 = none):" "Neue Größe des Swap (0 = keiner):")" --entry-text="1G") || return 1
    if [[ $keep_programs == no ]]; then
      psize=$(z --entry --text="$(t "Size of /programs (0 = none):" "Größe von /programs (0 = keins):")" --entry-text="0") || return 1
    fi
  fi

  local rows=() id items
  for id in $BACKUP_DEFAULT; do rows+=(TRUE "$id" "$(item_label "$id")"); done
  items=$(z --list --checklist --height=420 --separator=" " \
    --text="$(t "Save this system data (outside /home) to /home/.partitioning-refresh?\nNothing selected = no backup." "Diese Systemdaten (außerhalb von /home) nach /home/.partitioning-refresh sichern?\nNichts ausgewählt = keine Sicherung.")" \
    --column="" --column=ID --column="$(t Content Inhalt)" "${rows[@]}") || return 1

  z --question --ok-label="$(t "Format / and continue" "/ formatieren und fortfahren")" --cancel-label="$(t Cancel Abbrechen)" \
    --text="<b>$(t "/ (root) will be formatted - all programs and settings outside /home are lost." "/ (root) wird formatiert - alle Programme und Einstellungen außerhalb von /home gehen verloren.")</b>\n\n/home: $(t "stays untouched" "bleibt unverändert")\n/programs: $([[ -z "$prog" ]] && echo - || { [[ $keep_programs == yes ]] && t keep behalten || t format formatieren; })\n$(t "Layout" "Aufteilung"): $([[ $keep_layout == yes ]] && t "unchanged" "unverändert" || echo "/ $root, swap $swap${psize:+, programs $psize}")\n$(t "Backup" "Sicherung"): ${items:-$(t none keine)}\n\n$(t "Continue?" "Fortfahren?")" \
    || { t "Cancelled." "Abgebrochen."; echo; return 1; }

  local envs=(PARTITIONING_LANG="$PARTITIONING_LANG" ASSUME_YES=1 KEEP_PROGRAMS="$keep_programs" KEEP_LAYOUT="$keep_layout" BACKUP_ITEMS="$items")
  [[ $keep_layout == no ]] && envs+=(ROOT_SIZE="$root" SWAP_SIZE="$swap" PROGRAMS_SIZE="${psize:-0}")
  run_step sudo env "${envs[@]}" "$DIR/linux-live-refresh.sh" "$vg" || return 1

  if mountpoint -q /target; then
    offer_installer "$(t "Next: start the installer, choose manual partitioning as installation type and click <b>Expert mode</b> on the partitioning page.\n\nCreate your user with the <b>same user name</b> as before: $(val USERS)\nComputer name as before: $(val HOSTNAME)\n\nWhen the installer pauses, run this wizard again and choose step 2." "Weiter: den Installer starten, als Installationsart die manuelle Partitionierung wählen und auf der Seite Partitionierung auf <b>Expertenmodus</b> klicken.\n\nDen Benutzer mit dem <b>gleichen Benutzernamen</b> wie vorher anlegen: $(val USERS)\nRechnername wie vorher: $(val HOSTNAME)\n\nWenn der Installer anhält, diesen Assistenten erneut starten und Schritt 2 wählen.")"
  else
    z --warning --text="$(t "Next: start the installer (manual partitioning) and assign the volumes.\n\n<b>Do NOT format /home!</b>\n\nCreate your user with the same user name as before: $(val USERS)\nComputer name as before: $(val HOSTNAME)" "Weiter: den Installer starten (manuelle Partitionierung) und die Volumes zuordnen.\n\n<b>/home auf KEINEN Fall formatieren!</b>\n\nDen Benutzer mit dem gleichen Benutzernamen wie vorher anlegen: $(val USERS)\nRechnername wie vorher: $(val HOSTNAME)")"
  fi
}

# --- 3. step 2: during/after the installation ---
after_install() {
  if mountpoint -q /target; then
    # expert-mode installer (e.g. Linux Mint 27): fstab, flatpak/snap, initramfs
    z --question --text="$(t "Expert-mode installation detected (/target is mounted).

This writes /etc/fstab of the new system, moves flatpak/snap to /programs (if present) and rebuilds the initramfs.

Run it while the installer pauses and asks you to write /etc/fstab.

Continue?" \
"Installation im Expertenmodus erkannt (/target ist eingehängt).

Das schreibt die /etc/fstab des neuen Systems, verschiebt flatpak/snap nach /programs (falls vorhanden) und baut die initramfs neu.

Bitte ausführen, während der Installer anhält und verlangt, /etc/fstab zu schreiben.

Fortfahren?")" || return 1
    local restore_env=()
    local backup_rel
    backup_rel=$(sed -n 's/^BACKUP_DIR=//p' /tmp/partitioning-state 2>/dev/null | tail -n1)
    if [[ -n "$backup_rel" ]]; then
      # only what is really in the backup (the folder is readable for root only)
      local present rows=() id sel
      present=" $(sudo ls "/target/home/$backup_rel" 2>/dev/null | sed -n 's/\.tar\.gz$//p' | tr '\n' ' ') "
      for id in $RESTORE_DEFAULT usr-local opt root-home; do
        [[ "$present" == *" $id "* ]] || continue
        rows+=("$([[ " $RESTORE_DEFAULT " == *" $id "* ]] && echo TRUE || echo FALSE)" "$id" "$(item_label "$id")")
      done
      if (( ${#rows[@]} )); then
        sel=$(z --list --checklist --height=380 --separator=" " \
          --text="$(t "<b>Copy back into the new system</b>\n(the backup itself stays in /home/$backup_rel)" "<b>Ins neue System zurückspielen</b>\n(die Sicherung selbst bleibt in /home/$backup_rel erhalten)")" \
          --column="" --column=ID --column="$(t Content Inhalt)" "${rows[@]}") || return 1
      else
        sel=""
      fi
      restore_env=(RESTORE_ITEMS="$sel")
    fi
    run_step sudo env PARTITIONING_LANG="$PARTITIONING_LANG" "${restore_env[@]}" "$DIR/linux-live-target.sh"
  else
    z --question --text="$(t "This moves flatpak and snap data of the new installation to the programs volume.

Run it only after the installation has finished and <b>before rebooting</b>.

Continue?" \
"Das verschiebt die flatpak- und snap-Daten der neuen Installation auf das programs-Volume.

Nur ausführen, wenn die Installation abgeschlossen ist, und <b>vor dem Neustart</b>.

Fortfahren?")" || return 1
    run_step sudo env PARTITIONING_LANG="$PARTITIONING_LANG" "$DIR/linux-live-2.sh"
  fi
}

# --- where are we? Only the options that fit the current state are offered ---
# none      nothing prepared yet               -> 1 (new installation), 3 (refresh, if LVM exists)
# prepared  /target mounted, installer has not copied the system yet -> start the installer
# paused    /target holds the copied system, fstab not written yet  -> 2
# done      step 2 has written the fstab        -> continue the installer / reboot
# classic   prepared for a classic installer    -> 2 after the installation
detect_state() {
  if mountpoint -q /target; then
    if [[ ! -d /target/usr/bin || ! -f /target/etc/fstab ]]; then
      echo prepared
    elif grep -q '^# partitioning: generated by linux-live-target.sh' /target/etc/fstab 2>/dev/null; then
      echo "done"
    else
      echo paused
    fi
  elif grep -q '^MOUNT_TARGET=0' /tmp/partitioning-state 2>/dev/null; then
    echo classic
  else
    echo none
  fi
}

show_all=0
while true; do
  state=$(detect_state)
  lang_button="$(t "Sprache: Deutsch" "Language: English")"
  all_button="$( (( show_all )) && t "Suggested options" "Passende Optionen" || t "All options" "Alle Optionen")"
  opt1=(1 "$(t "Before the installation: prepare disk and LVM" "Vor der Installation: Platte und LVM vorbereiten")")
  opt3=(3 "$(t "Before the installation: refresh an existing installation (keeps /home)" "Vor der Installation: vorhandene Installation auffrischen (/home bleibt)")")
  opt2=(2 "$(t "During/after the installation: fstab (expert mode), flatpak/snap, restore" "Während/nach der Installation: fstab (Expertenmodus), flatpak/snap, Wiederherstellung")")
  rows=()
  if (( show_all )); then
    rows=(TRUE "${opt1[@]}" FALSE "${opt3[@]}" FALSE "${opt2[@]}")
    text="$(t "All options (the current state is ignored):" "Alle Optionen (der aktuelle Stand wird nicht beachtet):")"
  else
    case "$state" in
      none)
        rows=(TRUE "${opt1[@]}")
        [[ -n "$(sudo vgs --noheadings -o vg_name 2>/dev/null)" ]] && rows+=(FALSE "${opt3[@]}")
        text="$(t "Nothing has been prepared yet. What do you want to do?" "Es ist noch nichts vorbereitet. Was möchtest du tun?")" ;;
      prepared)
        text="$(t "The volumes are prepared and mounted under /target.\n\nNext: start the installer, choose manual partitioning as installation type and click <b>Expert mode</b> on the partitioning page. When the installer pauses and asks you to write /etc/fstab, start this wizard again." "Die Volumes sind vorbereitet und unter /target eingehängt.\n\nWeiter: den Installer starten, als Installationsart die manuelle Partitionierung wählen und auf der Seite Partitionierung auf <b>Expertenmodus</b> klicken. Wenn der Installer anhält und verlangt, /etc/fstab zu schreiben, diesen Assistenten erneut starten.")" ;;
      paused)
        rows=(TRUE "${opt2[@]}")
        text="$(t "The installer has copied the system and is waiting for the fstab:" "Der Installer hat das System kopiert und wartet auf die fstab:")" ;;
      done)
        text="$(t "Step 2 is done (fstab written).\n\nContinue the installation in the installer; afterwards you can reboot." "Schritt 2 ist erledigt (fstab geschrieben).\n\nDie Installation im Installer fortsetzen; danach kann neu gestartet werden.")" ;;
      classic)
        rows=(TRUE "${opt2[@]}")
        text="$(t "Prepared for a classic installer. After the installation (before rebooting):" "Für einen klassischen Installer vorbereitet. Nach der Installation (vor dem Neustart):")" ;;
    esac
  fi

  if (( ${#rows[@]} )); then
    choice=$(z --list --radiolist --height=320 --text="$text" \
      --extra-button="$all_button" --extra-button="$lang_button" \
      --column="" --column="$(t Step Schritt)" --column="$(t Description Beschreibung)" "${rows[@]}")
  else
    # nothing to choose in this state: only a hint
    start_button="$(t "Start installer (expert mode)" "Installer starten (Expertenmodus)")"
    extra=()
    [[ $state == prepared && -n "$(installer_cmd)" ]] && ! pgrep -x live-installer >/dev/null && extra=(--extra-button="$start_button")
    choice=$(z --info --text="$text" "${extra[@]}" --extra-button="$all_button" --extra-button="$lang_button")
  fi
  rc=$?
  if [[ "$choice" == "$lang_button" ]]; then
    if [[ $PARTITIONING_LANG == de ]]; then PARTITIONING_LANG=en; else PARTITIONING_LANG=de; fi
    export PARTITIONING_LANG
    apply_keyboard
    continue
  fi
  if [[ -n "${start_button:-}" && "$choice" == "$start_button" ]]; then
    start_installer
    finish 0
  fi
  if [[ "$choice" == "$all_button" ]]; then
    show_all=$(( ! show_all ))
    continue
  fi
  (( rc == 0 )) && (( ${#rows[@]} )) || finish 0
  break
done

case "$choice" in
  1) prepare_disk; finish $? ;;
  2) after_install; finish $? ;;
  3) refresh_install; finish $? ;;
  *) finish 0 ;;
esac
