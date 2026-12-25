#!/usr/bin/env bash
set -euo pipefail

# Fetch the VIP9000 *userspace* runtime for the Allwinner A733 NPU, verify it,
# and (when a cross toolchain is present) build the `vpm_run` model runner.
#
# Why this exists
# ---------------
# oot-vipcore provides the kernel side: it creates /dev/vipcore. That is only
# half of the stack. Inference needs the VeriSilicon/Allwinner VIPLite 2.x
# user-space driver, which is a pair of closed-source shared objects:
#
#   libNBGlinker.so   loads a compiled NBG graph and drives the NPU
#   libVIPhal.so      the HAL that does the ioctls against /dev/vipcore
#
# (libVIPlite.so / libVIPuser.so are the *v1.13* API for VIP-Nano parts and are
# not what a VIP9000 uses - do not go looking for them.)
#
# Source: the ai-sdk example tree that Radxa's Cubie A7A documentation points at
# for its Allwinner A733 boards (same NPU, same chip productID 0x1000003b):
#
#   https://docs.radxa.com/en/cubie/a7a/app-dev/npu-dev/cubie-vpm-run
#   https://github.com/ZIFENG278/ai-sdk   machinfo/a733: NPU_VERSION=v3, NPU_SW_VERSION=v2.0
#
# Pinned by commit and SHA256: nothing is installed unless the bytes match.
#
# Licensing - read before publishing anything
# -------------------------------------------
# Those .so are proprietary Allwinner/VeriSilicon binaries and the mirror repo
# carries no LICENSE file. Using them on your own board is a different act from
# redistributing them inside a community image: review the terms that apply to
# you first, or build the image with WITH_NPU=0. This script never commits them;
# they land in out/ (gitignored).
#
# Not covered by this script, and intentionally so: the ACUITY Toolkit, the x86
# host tool that compiles ONNX/Caffe/TF into NBG. Allwinner distributes it as a
# Docker archive through their own download portal, so model *compilation* stays
# vendor-gated. Running pre-compiled NBG files is what the payload here enables.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

SDK_REPO="${NPU_SDK_REPO:-ZIFENG278/ai-sdk}"
# Tagged release does not exist upstream; pin the commit we verified.
SDK_SHA="${NPU_SDK_SHA:-fc90006d0f6569da2f6726c2d8395877686f5aca}"
# The tree ships one build per toolchain/glibc generation. The A733 dir is the
# gcc-13 build; its highest GLIBC symbol version is 2.29, so it loads fine on
# Debian 13 and on Arch (both far newer). Other variants in the tree:
# glibc-gcc10_2_0, glibc-gcc11_3_0, aarch64-none-linux-gnu.
LIB_VARIANT="${NPU_LIB_VARIANT:-glibc-gcc13_2_0}"
RAW_BASE="https://raw.githubusercontent.com/${SDK_REPO}/${SDK_SHA}"
SDK_LIB_PATH="viplite-tina/lib/${LIB_VARIANT}/v2.0"

DEST_DIR="${1:-${NPU_DEST:-$REPO_ROOT/out/npu-userspace}}"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
NO_BUILD="${NO_BUILD:-0}"

# path-in-repo -> sha256
BLOBS=(
    "libNBGlinker.so"
    "libVIPhal.so"
)
declare -A BLOB_SHA256=(
    ["libNBGlinker.so"]="bc7be2d3d09433af0c58737864e6ece3efe08ba8fa265d44f1080decc4d26e82"
    ["libVIPhal.so"]="b2e534c9eed89f814aa9825b29d9d078392b420d4cf520bb10e7771ed448e6ea"
)
SOURCES=(
    "vip_lite.h"
    "vip_lite_common.h"
    "vpm_run.c"
)
declare -A SOURCE_SHA256=(
    ["vip_lite.h"]="33fee8f985210cb34f14b7e2b0614096e6972718f87d8107497521d561d9df41"
    ["vip_lite_common.h"]="d807216e8376de4729de074ecb1b91cd5ccab279ef18543acd3adb61b1a1518e"
    ["vpm_run.c"]="b97f1ada998ce5b2261ae1e3adbbf19960d047dfd7dc2606130abbde5512ae71"
)

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# fetch <url> <expected-sha256> <dest-file> <label>
fetch() {
    local url="$1" want="$2" dest="$3" label="$4"
    if [ -f "$dest" ] && [ "$(sha256sum "$dest" | awk '{print $1}')" = "$want" ]; then
        echo "    $label: already present, hash matches"
        return 0
    fi
    curl -fsSL --retry 3 --max-time 120 -o "$TMP_DIR/$label" "$url" || {
        echo "ERROR: could not download $url" >&2
        return 1
    }
    local got
    got="$(sha256sum "$TMP_DIR/$label" | awk '{print $1}')"
    if [ "$got" != "$want" ]; then
        echo "ERROR: SHA256 mismatch for $label" >&2
        echo "  expected: $want" >&2
        echo "  actual:   $got" >&2
        echo "  Upstream content changed? Re-verify the file by hand, then update" >&2
        echo "  the pin in $(basename "${BASH_SOURCE[0]}")." >&2
        return 1
    fi
    install -Dm0644 "$TMP_DIR/$label" "$dest"
    echo "    $label: $(wc -c <"$dest") bytes, hash OK"
}

echo "==> VIP9000 userspace (VIPLite 2.0) from ${SDK_REPO}@${SDK_SHA:0:9}"
echo "    variant: $LIB_VARIANT"
mkdir -p "$DEST_DIR"

for name in "${BLOBS[@]}"; do
    echo "  blob $name"
    fetch "$RAW_BASE/$SDK_LIB_PATH/$name" "${BLOB_SHA256[$name]}" \
          "$DEST_DIR/$name" "$name"
done

# Keep the loader happy about the SONAMEs (they are unversioned, so the file name
# already matches; nothing to symlink) and sanity check the architecture: an
# x86_64 .so dropped into aarch64 /usr/lib fails only at first use.
READELF="${CROSS_COMPILE}readelf"
for name in "${BLOBS[@]}"; do
    if command -v "$READELF" >/dev/null 2>&1; then
        "$READELF" -h "$DEST_DIR/$name" | grep -q 'Machine:.*AArch64' || {
            echo "ERROR: $name is not AArch64 - refusing to stage it" >&2
            exit 1
        }
    fi
done

# ---- optional: build the vpm_run model runner -------------------------------
# Headers are in the same pinned tree, so the runner can be rebuilt reproducibly
# instead of being copied out of some vendor image. Needs an aarch64 cross
# compiler; without one the runtime libs are still staged and usable by any
# binary that links against them.
if [ "$NO_BUILD" = "1" ]; then
    echo "  vpm_run: NO_BUILD=1, skipped"
elif ! command -v "${CROSS_COMPILE}gcc" >/dev/null 2>&1; then
    echo "  vpm_run: ${CROSS_COMPILE}gcc not found - skipped (runtime libs staged anyway)."
    echo "           install it (Arch: aarch64-linux-gnu-gcc) or build this on the board."
else
    echo "  source for vpm_run"
    for name in "${SOURCES[@]}"; do
        case "$name" in
            vpm_run.c) src="examples/vpm_run/vpm_run.c" ;;
            *)         src="$SDK_LIB_PATH/inc/$name" ;;
        esac
        fetch "$RAW_BASE/$src" "${SOURCE_SHA256[$name]}" \
              "$DEST_DIR/build/$name" "$name"
    done
    echo "  building vpm_run"
    "${CROSS_COMPILE}gcc" -O2 -o "$TMP_DIR/vpm_run" \
        "$DEST_DIR/build/vpm_run.c" -I"$DEST_DIR/build" \
        -L"$DEST_DIR" -lNBGlinker -lVIPhal -lm
    install -Dm0755 "$TMP_DIR/vpm_run" "$DEST_DIR/vpm_run"
    echo "    vpm_run: $(wc -c <"$DEST_DIR/vpm_run") bytes"
fi

echo "==> Staged in $DEST_DIR"
ls -l "$DEST_DIR" | awk 'NR>1 && $5+0 > 0 {printf "    %-20s %s\n", $NF, $5}'
echo
echo "Install into a rootfs as:"
echo "    <rootfs>/usr/lib/libNBGlinker.so"
echo "    <rootfs>/usr/lib/libVIPhal.so"
echo "    <rootfs>/usr/local/bin/vpm_run"
echo "Test on the board (needs a compiled .nb model and /dev/vipcore):"
echo "    vpm_run <nbg-file>"
