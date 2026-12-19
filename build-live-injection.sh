#!/bin/bash
# build-live-injection.sh - builds live_injection.tar.gz for Ventoy/iVentoy live injection.
#
# Usage:  ./build-live-injection.sh /path/to/LiveInjection [output.tar.gz]
#
# /path/to/LiveInjection is a checkout or release of https://github.com/ventoy/LiveInjection
# (only its internal/ folder is used). The scripts end up in /home/partitioning in the live system.
# Same result as LiveInjection's pack.sh with the scripts placed in sysroot/home/partitioning.
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

[[ $# -ge 1 ]] || die "Usage: $0 /path/to/LiveInjection [output.tar.gz]"
li="$(readlink -f "$1")"
out="$(readlink -f "${2:-live_injection.tar.gz}")"
src="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

[[ -f "$li/internal/hook.sh" && -d "$li/internal/distro" ]] \
  || die "$li does not look like ventoy/LiveInjection (internal/hook.sh missing)."

# fixed directory name expected by Ventoy's injection hooks (see LiveInjection pack.sh)
workdir=live_injection_7ed136ec_7a61_4b54_adc3_ae494d5106ea
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/sysroot/home/partitioning" "$tmp/out/$workdir"
for f in linux-live-1.sh linux-live-2.sh linux-live-target.sh linux-live-refresh.sh partitioning-wizard.sh Partitioning-Wizard.desktop; do
  install -m 755 "$src/$f" "$tmp/sysroot/home/partitioning/$f"
done
for f in lang.sh backup-items.sh settings.conf README.md; do
  install -m 644 "$src/$f" "$tmp/sysroot/home/partitioning/$f"
done
# version shown by the wizard and written to the log: VERSION=... or git describe
version="${VERSION:-$(git -C "$src" describe --tags --always --dirty 2>/dev/null || true)}"
version="${version:-unknown} ($(date -u +%Y-%m-%d))"
echo "$version" > "$tmp/sysroot/home/partitioning/VERSION"
chmod 644 "$tmp/sysroot/home/partitioning/VERSION"
echo "Version: $version"

tar -C "$tmp" --owner=0 --group=0 --numeric-owner -czf "$tmp/out/$workdir/sysroot.tar.gz" sysroot
cp -a "$li/internal/distro" "$li/internal/hook.sh" "$tmp/out/$workdir/"
sed -i 's/\r$//' "$tmp/out/$workdir/hook.sh"
tar -C "$tmp/out" --owner=0 --group=0 --numeric-owner -czf "$out" "$workdir"

echo "Created $out"
