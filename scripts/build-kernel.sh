#!/usr/bin/env bash
set -euo pipefail

# Build Linux kernel (Image, 32-bit legacy uImage < 28 MiB, DTB, in-tree modules)
# for Orange Pi 4 Pro (Allwinner A733 / sun60iw2).
#
# Usage:
#   KERNEL_SRC=/path/to/linux-allwinner-a733 ./scripts/build-kernel.sh
#
# Optional env vars:
#   BUILD_DIR     Out-of-tree build dir (default: ./build/kernel)
#   ARCH          Target arch (default: arm64)
#   CROSS_COMPILE Cross toolchain prefix when building on x86_64/macOS (e.g. aarch64-linux-gnu-)
#   JOBS          Parallel jobs (default: nproc)
#   TEST_TAG      Side-by-side artifact tag (default: <kernelversion>-a733-test, e.g. 7.4.0-a733-test)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

KERNEL_SRC="${KERNEL_SRC:-$REPO_ROOT/../linux-allwinner-a733}"
BUILD_DIR="${BUILD_DIR:-$REPO_ROOT/build/kernel}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
ARCH="${ARCH:-arm64}"
JOBS="${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu)}"
MAX_UIMAGE_BYTES=$((28 * 1024 * 1024))

if [ ! -f "$KERNEL_SRC/Makefile" ]; then
    echo "ERROR: KERNEL_SRC not found at $KERNEL_SRC" >&2
    echo "Clone it first:" >&2
    echo "  git clone -b a733-7.3 https://github.com/wzk4work/linux-allwinner-a733.git \"$KERNEL_SRC\"" >&2
    exit 1
fi

mkdir -p "$BUILD_DIR" "$OUT_DIR"

MAKE_ARGS=(
    -C "$KERNEL_SRC"
    O="$BUILD_DIR"
    ARCH="$ARCH"
    -j"$JOBS"
)
if [ -n "${CROSS_COMPILE:-}" ]; then
    MAKE_ARGS+=(CROSS_COMPILE="$CROSS_COMPILE")
fi

echo "=== 1. Configuring kernel from configs/orangepi4pro_defconfig ==="
cp "$REPO_ROOT/configs/orangepi4pro_defconfig" "$BUILD_DIR/.config"
make "${MAKE_ARGS[@]}" olddefconfig

echo "=== 2. Building Image, DTB, and in-tree modules ==="
make "${MAKE_ARGS[@]}" Image allwinner/sun60i-a733-orangepi-4-pro.dtb modules

IMAGE="$BUILD_DIR/arch/arm64/boot/Image"
DTB="$BUILD_DIR/arch/arm64/boot/dts/allwinner/sun60i-a733-orangepi-4-pro.dtb"
KREL="$(make -s -C "$KERNEL_SRC" O="$BUILD_DIR" ARCH="$ARCH" kernelrelease)"
KVER="$(make -s -C "$KERNEL_SRC" O="$BUILD_DIR" ARCH="$ARCH" kernelversion)"
TEST_TAG="${TEST_TAG:-${KVER}-a733-test}"
UIMAGE="$OUT_DIR/uImage-${TEST_TAG}"

echo "=== 3. Packing 32-bit Legacy uImage (-A arm, load=0x41000000) ==="
mkimage -A arm -O linux -T kernel -C none \
    -a 0x41000000 -e 0x41000000 \
    -n "Linux-${KREL}" \
    -d "$IMAGE" "$UIMAGE"

UIMAGE_SIZE=$(wc -c < "$UIMAGE")
echo "uImage size: $((UIMAGE_SIZE / 1024 / 1024)) MiB (${UIMAGE_SIZE} bytes)"
if [ "$UIMAGE_SIZE" -ge "$MAX_UIMAGE_BYTES" ]; then
    echo "ERROR: uImage exceeds 28 MiB U-Boot safe limit (0x41000000..0x43000000)!" >&2
    exit 1
fi

cp "$DTB" "$OUT_DIR/sun60i-a733-orangepi-4-pro.dtb"
cp "$BUILD_DIR/.config" "$OUT_DIR/config-${KREL}"

echo "=== Kernel build complete: ${KREL} ==="
ls -lh "$UIMAGE" "$OUT_DIR/sun60i-a733-orangepi-4-pro.dtb" "$OUT_DIR/config-${KREL}"
