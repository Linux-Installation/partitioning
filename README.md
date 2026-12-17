# Linux-Installation - Partitioning

## Supported Distributions
Made for Ubuntu and its derivatives (e.g. Linux Mint), but should work on any distribution whose installer can use existing LVM logical volumes with ext4.
LVM on LUKS (encryption) is **not** supported by these scripts.

## Why
The Ubuntu and Linux Mint installers don't allow custom partitioning inside LVM.
These scripts create the logical volumes beforehand, so e.g. `/home` lives on its own volume and can be changed more easily later.

## Default layout

| Logical volume | Default size | Mount point | Variable |
| -------------- | ------------ | ----------- | -------- |
| root     | 40 GB | `/` | `ROOT_SIZE` |
| programs | 30 GB | `/programs` (flatpak and snap data) | `PROGRAMS_SIZE` |
| swap     | 1 GB  | swap | `SWAP_SIZE` |
| home     | 80 % of the remaining free space | `/home` | `HOME_PERCENT` |

Set `PROGRAMS_SIZE=0` to skip the programs volume entirely; then `linux-live-2.sh` is not needed (it exits without changes).

The remaining 20 % stays free in the volume group on purpose, e.g. for LVM snapshots or for growing a volume later (`lvextend -r`).
Note: 1 GB of swap is **not** enough for hibernation. If you need hibernation, set `SWAP_SIZE` to at least your RAM size.

The volume group is named `linux` (override with `VG=<name>`, and use the same value for both scripts).

## Installers with "expert mode" only (Linux Mint 27 / LMDE live-installer)
The live-installer used since Linux Mint 27 cannot assign LVM volumes itself; it only offers an *expert mode* in which the target file systems must already be mounted under `/target`.
`linux-live-1.sh` detects the live-installer automatically (override with `MOUNT_TARGET=1` or `MOUNT_TARGET=0`) and then also formats all volumes (ext4, swap) and mounts them under `/target` (`/`, `/home`, `/programs`, EFI at `/boot/efi`).

1. Run `linux-live-1.sh` (or step 1 of the wizard).
2. Start the installer and answer **Yes** to *Expert mode* at the partitioning step.
3. When the installer pauses and asks you to write `/etc/fstab`, run `sudo ./linux-live-target.sh` (or step 2 of the wizard). It writes `/target/etc/fstab` with UUIDs, moves flatpak/snap to `/programs` if present, and rebuilds the initramfs of the new system so it can activate LVM at boot.
4. Continue the installation and reboot.

## Linux Mint 27: post-installation script
On Linux Mint 27, step 2 also puts the [post-installation script](https://github.com/Linux-Installation/Linux-Mint-Installations-Script) (branch `main` by default) into the home folder of the new user(s) as `~/Linux-Mint-Installations-Script` (git clone, or the branch archive if git is missing; needs network). Configure or disable it in `settings.conf` (`MINT_SCRIPT=0`, `MINT_SCRIPT_REPO`, `MINT_SCRIPT_BRANCH`, `MINT_SCRIPT_DIR`). An existing folder is not changed.

## GRUB on LVM
GRUB cannot write its environment block (`grubenv`) on LVM and marks "recordfail" as broken, which makes the boot menu wait on every start. `linux-live-target.sh` sets `recordfail_broken` to 0 in `/etc/grub.d/00_header` of the new system (see https://forums.linuxmint.com/viewtopic.php?t=287026). Disable with `RECORDFAIL_FIX=0` in `settings.conf`.
Note: `/etc/grub.d/00_header` is a configuration file of the grub package; if a later grub update asks whether to keep the modified version, keep it.

## Refresh an existing installation (keeps /home)
`linux-live-refresh.sh` (or "refresh" in the wizard) reinstalls over an existing LVM installation without touching `/home`:

- finds the old system in the volume group (any LV names, e.g. Ubuntu's `root`, `home`, `swap_1`) and reads its fstab
- refuses to run if `/home` is not a separate volume; the home volume is never formatted, removed or resized (every destructive command is checked against it)
- asks whether to keep the content of `/programs`, and whether to keep the partitions and volume sizes (otherwise `/`, swap and, if not kept, `/programs` are recreated with new sizes)
- optionally saves system data that is not in `/home` to `/home/.partitioning-refresh/<date>/` (root only):
  network connections incl. Wi-Fi/VPN passwords, Bluetooth pairings, SSH host keys, printers, user crontabs, `/root`, `/usr/local`, `/opt`, APT sources, the complete `/etc` and lists of installed packages, flatpaks and snaps
- formats `/` and swap and, for expert-mode installers, mounts everything under `/target`
- carries all other entries of the old fstab (data volumes, NFS/CIFS shares) over into the new fstab unchanged; the volumes themselves are not touched. Old bind mounts into `/programs` are recreated by step 2. NFS/CIFS entries need `nfs-common`/`cifs-utils` in the new system
- a `/programs` volume in another volume group is never removed or moved, only formatted if it is not kept

Then install as usual; create the user with the **same user name** as before. When the installer pauses, the new user already exists, so step 2 checks it against the old users:
- same name, other UID/GID: asks to change the owner of the files in the home folder (`UID_FIX=yes|no`)
- an old user is missing and exactly one new user has another name: asks whether the old home folder should be used for the new user (renamed; the new, empty one is kept as `<home>.installer-default`; default: no, `HOME_ADOPT=yes|no`)
 At the installer's pause, step 2 (`linux-live-target.sh`) also restores the selected items (default: network, Bluetooth, SSH host keys, printers, crontabs; `RESTORE_ITEMS=...`) and warns if a user's UID changed. APT sources, `/etc` and the package lists are only kept for reference, since restoring them blindly can break a newer release.

Non-interactive: `ASSUME_YES=1 KEEP_PROGRAMS=yes|no KEEP_LAYOUT=yes|no BACKUP_ITEMS="..." sudo -E ./linux-live-refresh.sh <VG>`; `INFO_ONLY=1` only shows what was found.

## Graphical wizard
`partitioning-wizard.sh` (or the launcher `Partitioning-Wizard.desktop`) does both steps with dialog windows (zenity):
open the folder `/home/partitioning` in the file manager and double-click it.
A terminal window opens and shows every command that is executed; all questions (disk, sizes, confirmation) are asked in dialogs.
Run it once before the installation (step 1) and, if you use a programs volume, again after the installation before rebooting (step 2).
The file manager may ask whether to run the file or trust the launcher; confirm that.

## How to use (command line)
All steps happen in the live environment.

1. **Create the partitions and the LVM layout.**

   *Whole disk (simplest):* the script creates a new GPT partition table. **All data on the disk is lost.**
   - booted in UEFI mode: EFI system partition (1 GB, FAT32, `EFI_SIZE`) + LVM partition
   - booted in BIOS mode: BIOS boot partition (2 MB) + LVM partition
   ```bash
   sudo ./linux-live-1.sh /dev/sda             # or e.g. /dev/nvme0n1
   ```
   *Existing partition (e.g. dual boot):* create the partitions yourself beforehand (e.g. with GParted) and pass only the LVM partition:
   ```bash
   sudo ./linux-live-1.sh /dev/sda3
   ```
   Custom sizes, e.g. for small disks:
   ```bash
   sudo ROOT_SIZE=15G PROGRAMS_SIZE=8G ./linux-live-1.sh /dev/sda
   ```
   The script shows the target and asks for confirmation (`YES`).
2. If you already have an LVM volume group with the volumes `root`, `programs`, `swap` and `home`, skip step 1.
3. **Run the installer** ("Something else" / manual partitioning) and assign:
   - `linux-root` → ext4, `/`
   - `linux-programs` → ext4, `/programs` (only if created)
   - `linux-swap` → swap
   - `linux-home` → ext4, `/home`
   - UEFI: the EFI partition → EFI system partition; BIOS: install the boot loader to the disk (e.g. `/dev/sda`)
4. **Only with a programs volume: when the installation finishes, do *not* reboot yet. Choose "Continue testing" and run:**
   ```bash
   sudo ./linux-live-2.sh
   ```
   This moves `/var/lib/flatpak` and, if snap is installed in the target system, `/snap`, `/var/lib/snapd` and `/var/snap` to the programs volume and adds bind mounts to `/etc/fstab`.
   A backup of the original file is saved as `/etc/fstab.bak-partitioning`. The script refuses to run a second time on the same installation.
5. Reboot.

## [Optional] Ventoy live injection
With [Ventoy](https://github.com/ventoy) you can inject the scripts into the live environment (see https://www.ventoy.net/en/doc_live_injection.html).
Use the `partition-vX.tar.gz` file from the releases. The files will appear in `/home` (every distribution uses its own live username).

Create a directory `ventoy` on the ISO partition with a file `ventoy.json`:
```json
{
    "injection": [
        {
            "image": "/nameofyouriso.iso",
            "archive": "/partition-vX.tar.gz"
        }
    ]
}
```
Replace `nameofyouriso` and `partition-vX` with your actual file names and copy both files to the ISO partition.

## Migrating from older versions
Older versions of `linux-live-2.sh` linked `/var/lib/flatpak` with a symlink. The new version uses a bind mount for flatpak and snap alike. Existing installations keep working and don't need to be changed.

## iVentoy
iVentoy supports the same `live_injection.tar.gz` (Linux live injection). Assign it in the ISO's "Injection File" setting.
Note: iVentoy seems to keep the file in memory - after replacing the archive, restart iVentoy.

## Language
All scripts and the wizard speak German and English. The language is chosen in this order:
1. `PARTITIONING_LANG=de|en` (environment variable, also set by the language button in the wizard's main menu)
2. `PARTITIONING_LANG` in `settings.conf`
3. the live system's locale (`LANG`), if it is German
4. GeoIP: the country of your public IP address (Germany, Austria, Switzerland, Liechtenstein -> German). One request to `GEOIP_URL` (default `https://geoip.ubuntu.com/lookup`), 4 s timeout, cached in `/tmp` for the session. Disable with `GEOIP=0` in `settings.conf`.
5. keyboard layout `de`
6. English

Live systems started via iVentoy are always English, so there GeoIP (or `PARTITIONING_LANG=de` in `settings.conf`) decides.
`lang.sh` and `settings.conf` must stay in the same folder as the scripts.
When the wizard runs in German, it also switches the keyboard layout of the live session to German (`setxkbmap` and the desktop's own setting); switching the wizard to English restores the previous layout. Disable with `KEYBOARD_AUTO=0` in `settings.conf`.
