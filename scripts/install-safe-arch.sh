#!/usr/bin/env bash
set -euo pipefail

# Safe side-by-side installer on Orange Pi 4 Pro running Arch Linux ARM.
# Arch counterpart of scripts/install-safe.sh: same contract, different initramfs
# and module paths.
#
# NEVER modifies /boot/orangepiEnv.txt, so the previously working kernel stays
# the safe fallback (AGENTS.md guardrail 3).
#
# Run ON the board (aarch64, Arch Linux ARM) after build-kernel.sh + build-oot.sh.
#
# Optional env vars:
#   BUILD_DIR   Out-of-tree build dir      (default: ./build/kernel)
#   OUT_DIR     Artifacts from build-oot   (default: ./out)
#   TEST_TAG    Side-by-side tag           (default: <kernelversion>-a733-test)
#   PRESET      mkinitcpio preset name     (default: linux-opi4pro)
#   SKIP_OVERLAY=1   Do not install overlay/arch/ files

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$REPO_ROOT/build/kernel}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
PRESET="${PRESET:-linux-opi4pro}"
OVERLAY_DIR="$REPO_ROOT/overlay/arch"

if [ "$(uname -m)" != "aarch64" ]; then
    echo "ERROR: Run this script directly on the Orange Pi 4 Pro (aarch64)." >&2
    exit 1
fi

if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
fi
if [ "${ID:-}" != "arch" ]; then
    echo "ERROR: this installer expects Arch Linux (found ID=${ID:-unknown})." >&2
    echo "       Use scripts/install-safe.sh on Debian/Ubuntu." >&2
    exit 1
fi

for tool in mkinitcpio mkimage depmod; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: required tool '$tool' not found." >&2
        echo "       Install it first:  sudo pacman -S mkinitcpio uboot-tools kmod" >&2
        exit 1
    fi
done

if [ ! -f "$BUILD_DIR/Module.symvers" ]; then
    echo "ERROR: $BUILD_DIR/Module.symvers not found. Run scripts/build-kernel.sh first." >&2
    exit 1
fi

KREL="$(make -s -C "$BUILD_DIR" kernelrelease)"
KVER="$(make -s -C "$BUILD_DIR" kernelversion)"
TEST_TAG="${TEST_TAG:-${KVER}-a733-test}"

# Arch is merged-usr: /lib is a symlink to /usr/lib, so modules_install lands in
# /usr/lib/modules. Resolve it explicitly so the extra/ handling below is correct
# on both merged-usr and a hypothetical split-usr system.
if [ -d /usr/lib/modules ]; then
    MOD_BASE=/usr/lib/modules
else
    MOD_BASE=/lib/modules
fi
MOD_DIR="$MOD_BASE/$KREL"

echo "Installing side-by-side kernel ${KREL} on Arch Linux (${ID:-arch} ${VERSION_ID:-?}),"
echo "tag: ${TEST_TAG}, /boot/orangepiEnv.txt left untouched."

echo "=== 1. Installing in-tree modules ==="
sudo make -C "$BUILD_DIR" INSTALL_MOD_STRIP=1 modules_install

# Mirror the DMA policy of install-safe.sh: exactly one DMA driver may be
# installed for this kernel release (AGENTS.md guardrail 7).
if [ -f "$OUT_DIR/extra/sunxi-dma.ko" ]; then
    echo "=== 2. Removing conflicting sun6i-dma.ko (replaced by OOT A733 sunxi-dma.ko) ==="
    sudo rm -f "$MOD_DIR/kernel/drivers/dma/sun6i-dma.ko"
else
    echo "=== 2. Keeping mainline sun6i-dma.ko (Linux ${KVER} native A733 DMA) ==="
    sudo rm -f "$MOD_DIR/extra/sunxi-dma.ko"
fi

echo "=== 3. Installing OOT modules into $MOD_DIR/extra/ ==="
sudo mkdir -p "$MOD_DIR/extra"
if ! ls "$OUT_DIR"/extra/*.ko >/dev/null 2>&1; then
    echo "ERROR: no OOT modules in $OUT_DIR/extra. Run scripts/build-oot.sh first." >&2
    exit 1
fi
sudo cp "$OUT_DIR"/extra/*.ko "$MOD_DIR/extra/"
sudo depmod -a "$KREL"

echo "=== 4. Installing side-by-side /boot artifacts ==="
sudo install -m 0644 "$OUT_DIR/uImage-${TEST_TAG}" "/boot/uImage-${TEST_TAG}"
sudo mkdir -p "/boot/dtb-${TEST_TAG}/allwinner"
sudo install -m 0644 "$OUT_DIR/sun60i-a733-orangepi-4-pro.dtb" \
    "/boot/dtb-${TEST_TAG}/allwinner/sun60i-a733-orangepi-4-pro.dtb"
sudo install -m 0644 "$OUT_DIR/config-${KREL}" "/boot/config-${KREL}"

echo "=== 5. Generating initramfs (mkinitcpio) & 32-bit Legacy uInitrd ==="
# The preset pins ALL_kver to KREL and points ALL_config at our own file, so the
# hook list of this kernel never leaks into other presets on the system.
# 'autodetect' is deliberately absent: it would probe the build machine rather
# than the board whenever the initramfs is generated cross-arch.
sudo tee "/etc/mkinitcpio.d/${PRESET}.conf" >/dev/null <<'EOF'
# Installed by scripts/install-safe-arch.sh - do not edit in place.
# Referenced directly by the preset's ALL_config, so this file replaces
# /etc/mkinitcpio.conf for the linux-opi4pro preset only.
# Do NOT add 'autodetect': this kernel is routinely cross-built.
MODULES=()
HOOKS=(base udev keyboard block filesystems fsck)
COMPRESSION='zstd'
EOF

sudo tee "/etc/mkinitcpio.d/${PRESET}.preset" >/dev/null <<EOF
# Installed by scripts/install-safe-arch.sh - regenerated on every install.
ALL_kver='${KREL}'
ALL_config='/etc/mkinitcpio.d/${PRESET}.conf'

PRESETS=('default')

default_image='/boot/initramfs-${TEST_TAG}.img'
EOF

sudo mkinitcpio -p "$PRESET"

if [ ! -f "/boot/initramfs-${TEST_TAG}.img" ]; then
    echo "ERROR: mkinitcpio did not produce /boot/initramfs-${TEST_TAG}.img." >&2
    echo "       Check that the preset sets <preset>_image (see preset above)." >&2
    exit 1
fi

# U-Boot on this SoC only accepts 32-bit Legacy images (AGENTS.md guardrail 1).
sudo mkimage -A arm -O linux -T ramdisk -C none \
    -n "uInitrd-${KREL}" \
    -d "/boot/initramfs-${TEST_TAG}.img" "/boot/uInitrd-${TEST_TAG}"

echo "=== 6. Installing Xorg PrimaryGPU config for dual DRM (powervr + sunxi-drm) ==="
sudo mkdir -p /etc/X11/xorg.conf.d
sudo install -m 0644 "$REPO_ROOT/configs/xorg/10-sunxi-drm.conf" \
    /etc/X11/xorg.conf.d/10-sunxi-drm.conf

if [ "${SKIP_OVERLAY:-0}" != "1" ] && [ -d "$OVERLAY_DIR" ]; then
    echo "=== 7. Installing Arch BSP overlay (AIC8800 Bluetooth attach, modules-load) ==="
    sudo cp -a "$OVERLAY_DIR/." /
    sudo chmod 0755 /usr/local/bin/aic8800-bt-attach
    sudo systemctl daemon-reload
    sudo systemctl enable aic8800-bt.service
fi

echo ""
echo "Done! /boot/orangepiEnv.txt was NOT modified."
echo "Installed:"
echo "  /boot/uImage-${TEST_TAG}"
echo "  /boot/uInitrd-${TEST_TAG}"
echo "  /boot/dtb-${TEST_TAG}/allwinner/sun60i-a733-orangepi-4-pro.dtb"
echo "  $MOD_DIR/extra/"
echo ""
echo "Next steps:"
echo "  1. ./scripts/fetch-firmware.sh   (PowerVR GPU firmware, SHA256-verified)"
echo "  2. Test boot from U-Boot over serial (tools/serial/boot_test.sh), then"
echo "     switch orangepiEnv.txt only when satisfied (see README.md)."
