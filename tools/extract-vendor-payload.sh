#!/usr/bin/env bash
set -euo pipefail

# Extract the binary payload embedded in Orange Pi's u-boot_partition_fix.sh.
#
# That script is the vendor's own "my card no longer boots" repair tool. It
# carries, as a base64 + tar.gz blob after a `__PAYLOAD_START__` marker, the
# pieces nobody can regenerate:
#
#   bootloader-orangepi-4-pro.bin   combined boot0 + TF-A + SCP + U-Boot blob
#                                   (18178048 bytes, written at sector 16)
#   ref_boot.cmd / ref_boot.scr     the reference U-Boot script == the boot
#                                   contract every image must satisfy
#   sun60i-a733-*.dtb               vendor DTBs for the A733 boards
#   *.ko                            vendor modules (maxio, aic8800_*, can_*)
#   a733-config/                    vendor /etc fragments
#
# Where to get the script: the Allwinner BSP tree
# (Allwinner-A733-kernel/scripts/u-boot_partition_fix.sh) or a running board.
# It is NOT part of an Arch image, and the Debian 1.3.0 image's /usr/sbin does
# not contain it, so copy it off whichever source you have.
#
# Usage:
#   tools/extract-vendor-payload.sh <u-boot_partition_fix.sh> <destination-dir>
#
# scripts/build-image-arch.sh calls this when VENDOR_FIX_SCRIPT is set.

if [ $# -ne 2 ]; then
    echo "usage: $0 <u-boot_partition_fix.sh> <destination-dir>" >&2
    exit 2
fi
SRC="$1"
DEST="$2"

[ -f "$SRC" ] || {
    echo "ERROR: not a file: $SRC" >&2
    exit 1
}

LINE=$(grep -a -n '^__PAYLOAD_START__$' "$SRC" | head -n1 | cut -d: -f1)
[ -n "$LINE" ] || {
    echo "ERROR: no '__PAYLOAD_START__' marker in $SRC." >&2
    echo "       This is the marker u-boot_partition_fix.sh itself looks for." >&2
    exit 1
}

mkdir -p "$DEST"

# Same three steps the vendor script performs on the card: strip everything up to
# the marker, base64 -d, untar. tar picks gzip from the stream itself.
tail -n +"$((LINE + 1))" "$SRC" | base64 -d | tar -xz -C "$DEST"

echo "==> payload from $(basename "$SRC") -> $DEST"
for f in bootloader-orangepi-4-pro.bin ref_boot.cmd ref_boot.scr \
    sun60i-a733-orangepi-4-pro.dtb; do
    if [ -f "$DEST/$f" ]; then
        printf '    %-38s %10s bytes\n' "$f" "$(wc -c <"$DEST/$f")"
    else
        printf '    %-38s MISSING\n' "$f"
    fi
done
N_DTBS=$(find "$DEST" -maxdepth 1 -name '*.dtb' | wc -l)
N_KO=$(find "$DEST" -maxdepth 1 -name '*.ko' | wc -l)
echo "    (${N_DTBS} DTBs, ${N_KO} vendor modules in the payload)"
