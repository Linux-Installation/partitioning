# Linux-Installation - Partitioning

## Video
Linux Mint 27 via iVentoy: partitioning wizard, installer in expert mode and step 2 at the installer's pause.

| English | Deutsch |
| ------- | ------- |
| [![Install Linux Mint 27 on LVM (English)](https://img.youtube.com/vi/B2S6WYgDmt8/hqdefault.jpg)](https://youtu.be/B2S6WYgDmt8) | [![Linux Mint 27 auf LVM installieren (Deutsch)](https://img.youtube.com/vi/etGQIW5NFe0/hqdefault.jpg)](https://youtu.be/etGQIW5NFe0) |

## Supported Distributions
Made for Linux Mint and Ubuntu, but should work on any distribution whose installer can use existing LVM logical volumes with ext4.
Used with Linux Mint 27 Cinnamon (expert-mode installer) via iVentoy.
LVM on LUKS (encryption) is **not** supported by these scripts.

## Why
The Ubuntu and Linux Mint installers don't allow custom partitioning inside LVM.
These scripts create the logical volumes beforehand, so e.g. `/home` lives on its own volume and can be changed more easily later, and an existing installation can be refreshed without touching `/home`.

## Overview
| File | Purpose |
| ---- | ------- |
| `partitioning-wizard.sh`, `Partitioning-Wizard.desktop` | graphical wizard for all steps (double-click) |
| `linux-live-1.sh` | step 1, new installation: partitions and LVM layout |
| `linux-live-refresh.sh` | step 1, refresh an existing installation, keeps `/home` |
| `linux-live-target.sh` | step 2 for expert-mode installers (Linux Mint 27): fstab, flatpak/snap, restore, users, GRUB, initramfs |
| `linux-live-2.sh` | step 2 for classic installers: flatpak/snap to `/programs` |
| `settings.conf` | settings (language, GeoIP, keyboard, GRUB fix, post-installation script) |
| `lang.sh`, `backup-items.sh` | shared code, must stay next to the scripts |
| `build-live-injection.sh` | builds the archive for Ventoy/iVentoy live injection |

All steps run in the live environment.

## Graphical wizard
Open `/home/partitioning` in the file manager and double-click **Partitioning Wizard** (the file manager may ask whether to run or trust it).
A terminal window shows every executed command; the questions are asked in dialog windows (zenity).

- **Step 1:** prepare a disk or partition for a new installation
- **Step 3:** refresh an existing installation (keeps `/home`)
- **Step 2:** when the installer pauses (expert mode) or after the installation before rebooting (classic installer)

The wizard detects where the installation stands and only offers what fits:

| State | Offered |
| ----- | ------- |
| nothing prepared | step 1, and step 3 if an LVM volume group exists |
| volumes mounted under `/target`, installer not started yet | hint to start the installer in expert mode |
| installer paused, system copied to `/target` | step 2 |
| step 2 done | hint to continue the installer and reboot |
| prepared for a classic installer | step 2 (after the installation) |

The button **All options** shows every step regardless of the state.

When the volumes are prepared for an expert-mode installer, the wizard offers to start the installer with `sudo live-installer-expert-mode` (i.e. `live-installer --expert-mode`). This does not skip any page: choose manual partitioning as installation type, then the partitioning page shows an **Expert mode** button at the bottom left, so you don't have to select the LVM partition, click Edit and answer the LVM question. The installer runs in its own session and keeps running when the wizard is closed.

## Default layout (new installation)

| Logical volume | Default size | Mount point | Variable |
| -------------- | ------------ | ----------- | -------- |
| root     | 40 GB | `/` | `ROOT_SIZE` |
| programs | 30 GB | `/programs` (flatpak and snap data) | `PROGRAMS_SIZE` |
| swap     | 1 GB  | swap | `SWAP_SIZE` |
| home     | 80 % of the remaining free space | `/home` | `HOME_PERCENT` |

- `PROGRAMS_SIZE=0` skips the programs volume.
- The remaining 20 % stays free in the volume group on purpose, e.g. for LVM snapshots or for growing a volume later (`lvextend -r`).
- 1 GB of swap is **not** enough for hibernation; for hibernation set `SWAP_SIZE` to at least your RAM size.
- The volume group is named `linux` (`VG=<name>`).
- The wizard suggests 20 GB root and no programs volume for disks smaller than 100 GB.

## New installation (command line)
1. **Partitions and LVM layout**

   *Whole disk:* the script creates a new GPT partition table. **All data on the disk is lost**; leftover LVM on the disk is removed after the confirmation (refused if a volume group extends to other disks).
   - booted in UEFI mode: EFI system partition (1 GB, FAT32, `EFI_SIZE`) + LVM partition
   - booted in BIOS mode: BIOS boot partition (2 MB) + LVM partition
   ```bash
   sudo ./linux-live-1.sh /dev/sda                                   # or e.g. /dev/nvme0n1
   sudo ROOT_SIZE=20G PROGRAMS_SIZE=0 ./linux-live-1.sh /dev/sda     # custom sizes
   ```
   *Existing partition (e.g. dual boot):* create the partitions yourself (e.g. with GParted) and pass only the LVM partition:
   ```bash
   sudo ./linux-live-1.sh /dev/sda3
   ```
   The script shows the plan and asks for confirmation (`YES`, or `ASSUME_YES=1`).

2. **Install**
   - *Expert-mode installer (Linux Mint 27 / LMDE live-installer):* it cannot assign LVM volumes itself and expects the target file systems under `/target`. `linux-live-1.sh` detects the live-installer (override with `MOUNT_TARGET=1|0`) and also formats the volumes and mounts them under `/target` (`/`, `/home`, `/programs`, EFI at `/boot/efi`).
     Start the installer (`sudo live-installer-expert-mode`), choose manual partitioning as installation type and click **Expert mode** on the partitioning page (started without `--expert-mode`: select the LVM partition, click Edit and answer **Yes**). When it pauses and asks you to write `/etc/fstab`, run `sudo ./linux-live-target.sh` (or step 2 of the wizard). Then continue the installation.
   - *Classic installer* ("Something else" / manual partitioning): assign `linux-root` → ext4 `/`, `linux-programs` → ext4 `/programs` (if created), `linux-swap` → swap, `linux-home` → ext4 `/home`, the EFI partition → EFI system partition (BIOS: boot loader to the disk).
     With a programs volume: when the installation finishes, do **not** reboot; choose "Continue testing" and run `sudo ./linux-live-2.sh` (or step 2 of the wizard).

3. Reboot.

## What step 2 does
`linux-live-target.sh` (expert mode), run while the installer pauses:
- writes `/target/etc/fstab` with UUIDs of everything mounted under `/target` plus swap; after a refresh with the mount options of the old installation (e.g. `noatime`)
- moves flatpak (`/var/lib/flatpak`) and, if installed, snap (`/snap`, `/var/lib/snapd`, `/var/snap`) to `/programs` and adds bind mounts (via `linux-live-2.sh`); data already on a kept `/programs` wins, the installer's version is put aside as `<dir>.installer-default`
- after a refresh: restores the selected system data, carries over other fstab entries and checks the users (see below)
- **GRUB on LVM:** GRUB cannot write its environment block (`grubenv`) on LVM and marks "recordfail" as broken, which makes the boot menu wait on every start. Step 2 sets `recordfail_broken` to 0 in `/etc/grub.d/00_header` of the new system (see https://forums.linuxmint.com/viewtopic.php?t=287026; `RECORDFAIL_FIX=0` disables it). If a later grub update asks whether to keep the modified file, keep it.
- **Linux Mint 27:** puts the [post-installation script](https://github.com/Linux-Installation/Linux-Mint-Installations-Script) (branch `main` by default) into the home folder of the new user(s) as `~/Linux-Mint-Installations-Script` (git clone, or the branch archive if git is missing; needs network). An existing folder is not changed. Settings: `MINT_SCRIPT=0`, `MINT_SCRIPT_REPO`, `MINT_SCRIPT_BRANCH`, `MINT_SCRIPT_DIR`.
- rebuilds the initramfs of the new system, so it can activate LVM at boot

`linux-live-2.sh` (classic installer) only does the flatpak/snap part; it backs up the fstab as `/etc/fstab.bak-partitioning` and refuses to run twice.

## Refresh an existing installation (keeps /home)
`linux-live-refresh.sh <VG>` (or step 3 of the wizard) reinstalls over an existing LVM installation:

- finds the old system in the volume group (any LV names, e.g. Ubuntu's `root`, `home`, `swap_1`) and reads its fstab
- refuses to run if `/home` is not a separate volume; the home volume is **never** formatted, removed or resized (every destructive command is checked against it)
- asks whether to keep the content of `/programs`, and whether to keep the partitions and volume sizes (otherwise `/`, swap and, if not kept, `/programs` are recreated with new sizes); a `/programs` volume in another volume group is never removed or moved, only formatted if it is not kept
- optionally saves system data that is not in `/home` to `/home/.partitioning-refresh/<date>/` (root only): network connections incl. Wi-Fi/VPN passwords (NetworkManager and netplan), Bluetooth pairings, SSH host keys, printers, user crontabs, `/root`, `/usr/local`, `/opt`, APT sources, the complete `/etc`, the old fstab and lists of installed packages, flatpaks and snaps
- carries all other entries of the old fstab (data volumes, NFS/CIFS shares) over into the new fstab unchanged; the volumes themselves are not touched. NFS/CIFS entries need `nfs-common`/`cifs-utils` in the new system (step 2 warns)
- formats `/` and swap and, for expert-mode installers, mounts everything under `/target`

Then install as usual and create the user with the **same user name** as before. When the installer pauses, the new user already exists, so step 2:
- restores the selected items (default: network, Bluetooth, SSH host keys, printers, crontabs; `RESTORE_ITEMS="..."`). APT sources, `/etc` and the package lists are only kept for reference, since restoring them blindly can break a newer release.
- same user name, other UID/GID: asks to change the owner of the files in the home folder (`UID_FIX=yes|no`)
- an old user is missing and exactly one new user has another name: asks whether the old home folder should be used for the new user (renamed; the new, empty one is kept as `<home>.installer-default`; default: no, `HOME_ADOPT=yes|no`)

With a classic installer, do **not** let the installer format `/home`.

Non-interactive: `sudo ASSUME_YES=1 KEEP_PROGRAMS=yes|no KEEP_LAYOUT=yes|no BACKUP_ITEMS="..." ./linux-live-refresh.sh <VG>`; `INFO_ONLY=1` only shows what was found.

## Log
All scripts copy their complete output (including the executed commands) to `/tmp/partitioning.log` in the live system. Step 2 puts it into the new system as `/var/log/partitioning.log`, after a refresh also next to the backup in `/home/.partitioning-refresh/<date>/`.

## [Optional] Ventoy / iVentoy live injection
With [Ventoy](https://www.ventoy.net/en/doc_live_injection.html) or [iVentoy](https://www.iventoy.com/en/doc_live_injection.html) the scripts can be injected into the live system, where they appear in `/home/partitioning`.
The archive has to be built with [ventoy/LiveInjection](https://github.com/ventoy/LiveInjection) (a plain tar.gz of the scripts does not work):

```bash
git clone https://github.com/ventoy/LiveInjection
./build-live-injection.sh LiveInjection live_injection.tar.gz
```

The archive contains a `VERSION` file (from `git describe`, or `VERSION=... ./build-live-injection.sh ...`). The wizard shows it in its title bar and every log entry contains it, so you can check which version runs: `cat /home/partitioning/VERSION`.

Each release contains a ready-made `live_injection.tar.gz`, built by the GitHub Action `.github/workflows/release.yml` when a version tag is pushed (`git tag v2.0.0 && git push origin v2.0.0`; release notes from `release-notes/<tag>.md`).

**Ventoy:** copy `live_injection.tar.gz` and the ISO to the Ventoy partition and create `ventoy/ventoy.json`:
```json
{
    "injection": [
        {
            "image": "/nameofyouriso.iso",
            "archive": "/live_injection.tar.gz"
        }
    ]
}
```

**iVentoy:** select `live_injection.tar.gz` as "Injection File" of the ISO.
iVentoy seems to keep the file in memory: after replacing the archive, restart iVentoy.

## Language and keyboard
All scripts and the wizard speak German and English. The language is chosen in this order:
1. `PARTITIONING_LANG=de|en` (environment variable, also set by the language button in the wizard's main menu)
2. `PARTITIONING_LANG` in `settings.conf`
3. the live system's locale (`LANG`), if it is German
4. GeoIP: the country of the public IP address (Germany, Austria, Switzerland, Liechtenstein → German). One request to `GEOIP_URL` (default `https://geoip.ubuntu.com/lookup`), 4 s timeout, cached in `/tmp` for the session; `GEOIP=0` disables it
5. keyboard layout `de`
6. English

Live systems started via iVentoy are always English, so there GeoIP (or `PARTITIONING_LANG=de`) decides.
When the wizard runs in German, it also switches the keyboard layout of the live session to German; switching the wizard to English restores the previous layout (`KEYBOARD_AUTO=0` disables it).

## Migrating from older versions
Older versions of `linux-live-2.sh` linked `/var/lib/flatpak` with a symlink. The new version uses a bind mount for flatpak and snap alike. Existing installations keep working and don't need to be changed; a refresh that keeps `/programs` switches them to the bind mount.
