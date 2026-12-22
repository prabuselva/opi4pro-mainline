#!/usr/bin/env bash
set -euo pipefail

# Safe side-by-side installer on Orange Pi 4 Pro.
# NEVER modifies /boot/orangepiEnv.txt so vendor 6.6 remains the safe fallback kernel.
#
# Run ON the board after building with build-kernel.sh + build-oot.sh.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$REPO_ROOT/build/kernel}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"

if [ "$(uname -m)" != "aarch64" ]; then
    echo "ERROR: Run this script directly on the Orange Pi 4 Pro (aarch64)." >&2
    exit 1
fi

KREL="$(make -s -C "$BUILD_DIR" kernelrelease)"
KVER="$(make -s -C "$BUILD_DIR" kernelversion)"
TEST_TAG="${TEST_TAG:-${KVER}-a733-test}"
echo "Installing side-by-side kernel ${KREL} (tag: ${TEST_TAG}, keeping /boot/orangepiEnv.txt untouched)..."

echo "=== 1. Installing in-tree modules ==="
sudo make -C "$BUILD_DIR" INSTALL_MOD_STRIP=1 modules_install

if [ -f "$OUT_DIR/extra/sunxi-dma.ko" ]; then
    echo "=== 2. Removing conflicting sun6i-dma.ko (replaced by OOT A733 sunxi-dma.ko) ==="
    sudo rm -f "/lib/modules/${KREL}/kernel/drivers/dma/sun6i-dma.ko"
else
    echo "=== 2. Keeping mainline sun6i-dma.ko (Linux ${KVER} native A733 DMA) ==="
    sudo rm -f "/lib/modules/${KREL}/extra/sunxi-dma.ko"
fi

echo "=== 3. Installing OOT modules into /lib/modules/${KREL}/extra/ ==="
sudo mkdir -p "/lib/modules/${KREL}/extra"
sudo cp "$OUT_DIR/extra/"*.ko "/lib/modules/${KREL}/extra/"
sudo depmod -a "$KREL"

echo "=== 4. Installing side-by-side /boot artifacts ==="
sudo install -m 0644 "$OUT_DIR/uImage-${TEST_TAG}" "/boot/uImage-${TEST_TAG}"
sudo mkdir -p "/boot/dtb-${TEST_TAG}/allwinner"
sudo install -m 0644 "$OUT_DIR/sun60i-a733-orangepi-4-pro.dtb" "/boot/dtb-${TEST_TAG}/allwinner/sun60i-a733-orangepi-4-pro.dtb"
sudo install -m 0644 "$OUT_DIR/config-${KREL}" "/boot/config-${KREL}"

echo "=== 5. Generating initramfs & 32-bit Legacy uInitrd ==="
sudo update-initramfs -c -k "$KREL" || sudo update-initramfs -u -k "$KREL"
sudo mkimage -A arm -O linux -T ramdisk -C none \
    -n "uInitrd-${KREL}" \
    -d "/boot/initrd.img-${KREL}" "/boot/uInitrd-${TEST_TAG}"

echo "=== 6. Installing Xorg PrimaryGPU config for dual DRM (powervr + sunxi-drm) ==="
sudo mkdir -p /etc/X11/xorg.conf.d
sudo install -m 0644 "$REPO_ROOT/configs/xorg/10-sunxi-drm.conf" /etc/X11/xorg.conf.d/10-sunxi-drm.conf

echo ""
echo "Done! /boot/orangepiEnv.txt was NOT modified."
echo "Next steps:"
echo "  1. Run ./scripts/fetch-firmware.sh to install PowerVR GPU firmware."
echo "  2. Test boot from U-Boot (see README.md), then switch orangepiEnv.txt only when satisfied."
