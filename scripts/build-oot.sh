#!/usr/bin/env bash
set -euo pipefail

# Build all 6 out-of-tree (OOT) module groups in dependency order for Orange Pi 4 Pro (A733).
# Note: oot-drm MUST be built before oot-sound so KBUILD_EXTRA_SYMBOLS resolves snd_hdmi_get_func.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BUILD_DIR="${BUILD_DIR:-$REPO_ROOT/build/kernel}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out/extra}"
ARCH="${ARCH:-arm64}"
JOBS="${JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu)}"

if [ ! -f "$BUILD_DIR/Module.symvers" ]; then
    echo "ERROR: $BUILD_DIR/Module.symvers not found. Run scripts/build-kernel.sh first." >&2
    exit 1
fi

mkdir -p "$OUT_DIR"

COMMON_ARGS=(
    -C "$BUILD_DIR"
    ARCH="$ARCH"
    OOT_INC="$REPO_ROOT/oot/oot-inc"
    -j"$JOBS"
)
if [ -n "${CROSS_COMPILE:-}" ]; then
    COMMON_ARGS+=(CROSS_COMPILE="$CROSS_COMPILE")
fi

build_mod() {
    local name="$1"
    shift
    echo "=== Building ${name} ==="
    make "${COMMON_ARGS[@]}" M="$REPO_ROOT/oot/${name}" "$@" modules
}

KVER="$(make -s -C "$BUILD_DIR" kernelversion)"
KMAJ="${KVER%%.*}"
KREST="${KVER#*.}"
KMIN="${KREST%%.*}"
USE_MAINLINE_DMA="${USE_MAINLINE_DMA:-auto}"
if [ "$USE_MAINLINE_DMA" = "auto" ]; then
    if [ "$KMAJ" -gt 7 ] || { [ "$KMAJ" -eq 7 ] && [ "$KMIN" -ge 4 ]; }; then
        USE_MAINLINE_DMA=1
    else
        USE_MAINLINE_DMA=0
    fi
fi

if [ "$USE_MAINLINE_DMA" != "1" ]; then
    build_mod oot-dma
    cp "$REPO_ROOT/oot/oot-dma/sunxi-dma.ko" "$OUT_DIR/"
else
    echo "=== Skipping oot-dma (Linux ${KVER} uses mainline sun6i-dma) ==="
    rm -f "$OUT_DIR/sunxi-dma.ko"
fi

build_mod oot-drm
build_mod oot-sound KBUILD_EXTRA_SYMBOLS="$REPO_ROOT/oot/oot-drm/Module.symvers"
build_mod oot-vipcore
build_mod oot-ve

cp "$REPO_ROOT/oot/oot-drm/sunxidrm.ko" "$OUT_DIR/"
cp "$REPO_ROOT/oot/oot-vipcore/vipcore.ko" "$OUT_DIR/"
cp "$REPO_ROOT/oot/oot-ve/sunxi-ve.ko" "$OUT_DIR/"
find "$REPO_ROOT/oot/oot-sound" -name "*.ko" -exec cp {} "$OUT_DIR/" \;

echo "=== All OOT modules built in $OUT_DIR ==="
ls -lh "$OUT_DIR"/*.ko
