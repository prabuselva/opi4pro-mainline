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
# Same resolution order as build-image-arch.sh: real mkimage, then the
# repo wrapper for hosts without uboot-tools.
if command -v mkimage >/dev/null 2>&1; then
    MKIMAGE=(mkimage)
elif command -v python3 >/dev/null 2>&1 && [ -f "$REPO_ROOT/tools/mkimage-legacy.py" ]; then
    MKIMAGE=(python3 "$REPO_ROOT/tools/mkimage-legacy.py")
    echo "no mkimage on PATH; using tools/mkimage-legacy.py"
else
    echo "ERROR: need mkimage (uboot-tools) or python3 for tools/mkimage-legacy.py" >&2
    exit 1
fi

"${MKIMAGE[@]}" -A arm -O linux -T kernel -C none \
    -a 0x41000000 -e 0x41000000 \
    -n "Linux-${KREL}" \
    -d "$IMAGE" "$UIMAGE"

# Fail here rather than on the board: a Legacy header with the wrong ih_os makes
# U-Boot load every file and then abort with
#   ERROR: booting os 'Unknown OS' (N) is not supported
# and ih_arch has to stay 2 (arm) even though the payload is an arm64 Image,
# because the on-board U-Boot is 32-bit.
python3 - "$UIMAGE" <<'PY'
import struct, sys, zlib
raw = open(sys.argv[1], "rb").read(64)
if len(raw) < 64 or struct.unpack_from(">I", raw, 0)[0] != 0x27051956:
    sys.exit("ERROR: no Legacy uImage magic")
os_, arch, typ = raw[28], raw[29], raw[30]
errs = []
if os_ != 5:
    errs.append(f"ih_os={os_}, U-Boot would say 'Unknown OS ({os_})' - must be 5 (linux)")
if arch != 2:
    errs.append(f"ih_arch={arch}, must be 2 (arm): the on-board U-Boot is 32-bit")
if typ != 2:
    errs.append(f"ih_type={typ}, must be 2 (kernel)")
if zlib.crc32(raw[:4] + b"\0\0\0\0" + raw[8:], 0) != struct.unpack_from(">I", raw, 4)[0]:
    errs.append("ih_hcrc does not match the header bytes")
if errs:
    sys.exit("ERROR: " + "; ".join(errs))
PY
echo "uImage header: arm linux kernel (ok)"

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
