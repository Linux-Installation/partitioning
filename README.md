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

## [Optional] Ventoy / iVentoy live injection
With [Ventoy](https://www.ventoy.net/en/doc_live_injection.html) or [iVentoy](https://www.iventoy.com/en/doc_live_injection.html) the scripts can be injected into the live system, where they appear in `/home/partitioning`.
The archive has to be built with [ventoy/LiveInjection](https://github.com/ventoy/LiveInjection) (a plain tar.gz of the scripts does not work):

```bash
git clone https://github.com/ventoy/LiveInjection
./build-live-injection.sh LiveInjection live_injection.tar.gz
```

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

Used with Linux Mint 27 Cinnamon via iVentoy.

## Migrating from older versions
Older versions of `linux-live-2.sh` linked `/var/lib/flatpak` with a symlink. The new version uses a bind mount for flatpak and snap alike. Existing installations keep working and don't need to be changed.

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
