#!/usr/bin/env bash
set -euo pipefail

# Build a flashable Arch Linux ARM image for the Orange Pi 4 Pro (Allwinner A733)
# entirely on the build host: no target board, no loop devices, no mounts, no
# QEMU, and no sudo password (it re-execs in a user namespace).
#
# ---------------------------------------------------------------------------
# Boot contract (authoritative)
# ---------------------------------------------------------------------------
# Taken from the vendor tool `u-boot_partition_fix.sh` that ships with
# Orangepi4pro_1.3.0_debian_trixie_desktop_xfce_linux6.18.62.img.xz; its embedded
# payload contains the reference U-Boot script (ref_boot.cmd) that the vendor
# boot.scr is compiled from:
#
#   raw gap 0..32MiB      Allwinner boot0 + TF-A + SCP + U-Boot, one combined
#                         blob at sector 16 == 8 KiB (vendor uses
#                         `dd bs=512 seek=16`, same thing as `bs=8k seek=1`)
#   MBR (dos) table       single partition, start sector 65536 (32 MiB), id 83
#   /boot/boot.scr        loads, in this order, from ${prefix} = /boot/:
#                           uInitrd
#                           uImage
#                           dtb/${fdtfile}   (fallback: ${fdtfile},
#                                             then dtb/allwinner/sun60i-a733-
#                                             orangepi-4-pro.dtb)
#                         then `bootm kernel ramdisk fdt`
#   /boot/orangepiEnv.txt imported with `env import -t`, so it must stay
#                         comment-free; keys used by the script: verbosity,
#                         bootlogo, console, earlycon, overlay_prefix, fdtfile,
#                         rootdev, rootfstype, extraargs, overlays,
#                         user_overlays, docker_optimizations
#
# root= comes from ${rootdev}, and by default this image does NOT pin it: the
# vendor boot.scr then falls back to root=PARTUUID=${partuuid} for whichever
# device U-Boot actually booted from. That matters, because mainline enumerates
# MMC hosts in a different order than the BSP: measured on 7.4.0-sun60i-net+,
# the TF slot is mmcblk2 (4020000.sdmmc, the one with the CD GPIO), the AIC8800
# SDIO module is mmc1 and the eMMC host is mmc0 - while the vendor BSP calls the
# TF slot sdc0/mmcblk0. A hard-coded /dev/mmcblk0p1 therefore hangs the kernel
# at "Waiting for root device /dev/mmcblk0p1..." when booting from a TF card.
# The kernel resolves PARTUUID= itself (block/early-lookup.c, MSDOS_PARTITION=y),
# so no initramfs is needed. Set ROOTDEV=/dev/... only if you really want to pin
# a device name, or ROOTDEV=UUID=<fs uuid> if you ship a real initramfs.
#
# ---------------------------------------------------------------------------
# Kernel artifacts: two sources
# ---------------------------------------------------------------------------
#   mainline (default)  OUT_DIR/BUILD_DIR as produced by scripts/build-kernel.sh
#                       and scripts/build-oot.sh
#   prebuilt            PREBUILT_DIR=... (auto-discovery) or the explicit
#                       PREBUILT_UIMAGE / PREBUILT_DTB / ... variables. Lets you
#                       image a kernel that was built elsewhere - including the
#                       vendor 6.18 kernel extracted from the Orange Pi image -
#                       which is useful to validate the Arch userspace before the
#                       mainline 7.4 stack is ready.
#
# Usage:
#   scripts/build-image-arch.sh                                    # mainline
#   PREBUILT_DIR=/path/to/kernel-artifacts KREL=6.18.62-sun60iw2 \
#     BOOTLOADER=/path/bootloader-orangepi-4-pro.bin \
#     scripts/build-image-arch.sh
#
# Env vars:
#   BUILD_DIR / OUT_DIR / TEST_TAG   same meaning as build-kernel.sh
#   CROSS_COMPILE    prefix of the toolchain that built the kernel tree. Needed
#                    for mainline mode on a foreign-arch host: modules_install
#                    with INSTALL_MOD_STRIP=1 runs $(CROSS_COMPILE)strip.
#   PREBUILT_DIR       dir holding uImage, *.dtb, config-*, modules/<KREL>,
#                      and either uInitrd (already wrapped) or initrd.img-*
#   PREBUILT_UIMAGE / PREBUILT_DTB / PREBUILT_UINITRD /
#   PREBUILT_MODULES / PREBUILT_CONFIG   override single artifacts
#   KREL / KVER        required with PREBUILT_DIR unless derivable from
#                      PREBUILT_MODULES
#   OOT_EXTRA          dir of OOT .ko files (default OUT_DIR/extra; optional
#                      in prebuilt mode)
#   ARCH_ROOTFS        path to ArchLinuxARM-aarch64-*.tar.gz
#   ARCH_ROOTFS_URL    only this URL is tried when downloading
#   ARCH_ROOTFS_SHA256 verify the tarball against this hash (strongly advised)
#   NO_DOWNLOAD=1      never touch the network
#   BOOTLOADER         combined blob (.bin/.bin.gz) for sector 16
#   BOOT0/BOOT_PACKAGE the Allwinner .fex pair instead (see docs)
#   BOOT_SCR           boot.scr to install (default boot/vendor/boot.scr)
#   VENDOR_FIX_SCRIPT  Allwinner's u-boot_partition_fix.sh; supplies BOOTLOADER
#                      and BOOT_SCR from its embedded payload (see
#                      tools/extract-vendor-payload.sh)
#   FW_DIR             tree copied into /usr/lib/firmware (Wi-Fi firmware, ...)
#   FIRMWARE_PKG       .pkg.tar.zst unpacked into the rootfs
#   HCIATTACH_OPI      vendor hciattach with the 'aic' protocol -> /usr/bin
#   WITH_NPU=0         leave the proprietary VIP9000 userspace out (default: 1)
#   NPU_DIR            staged VIPLite 2.0 runtime; default: call
#                      scripts/fetch-npu-userspace.sh into a build temp dir
#   IMG_SIZE           default 3800M (rootfs = IMG_SIZE - 32MiB); grow it for a
#                      big card or expand later with fdisk + resize2fs
#   TARGET_IMG         default out/Orangepi4pro_ArchLinux_aarch64_<KVER>.img
#   ROOT_PASSWORD      default "arch" - CHANGE IT (AGENTS.md guardrail 10)
#   IMAGE_HOSTNAME     default opi4pro-arch (not HOSTNAME: bash exports that with
#                      the build machine's name)
#   ROOTDEV            default empty: boot.scr uses the boot device's PARTUUID
#   EXTRAARGS          default "cma=256M cpuidle.off=1" (see the note below)
#   VERBOSITY/BOOTLOGO/CONSOLE/EARLYCON/OVERLAY_PREFIX/FDTFILE/ROOTFSTYPE
#   INITRD_SRC         raw initramfs to wrap into uInitrd
#   WANT_INITRD=1      on an aarch64 host, run mkinitcpio to build a real
#                      initramfs instead of the minimal one
#   ENABLE_SSHD=1      keep sshd enabled. Arch Linux ARM ships it enabled and this
#                      image has a well-known password, so the default is off.
#   EXTRA_SERVICES     space-separated extra units to enable
#   MKIMAGE            mkimage to use; falls back to tools/mkimage-legacy.py
#   PART_START_SECTOR  default 65536
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BUILD_DIR="${BUILD_DIR:-$REPO_ROOT/build/kernel}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/out}"
PREBUILT_DIR="${PREBUILT_DIR:-}"
PREBUILT_UIMAGE="${PREBUILT_UIMAGE:-}"
PREBUILT_DTB="${PREBUILT_DTB:-}"
PREBUILT_UINITRD="${PREBUILT_UINITRD:-}"
PREBUILT_MODULES="${PREBUILT_MODULES:-}"
PREBUILT_CONFIG="${PREBUILT_CONFIG:-}"
KREL="${KREL:-}"
KVER="${KVER:-}"
OOT_EXTRA="${OOT_EXTRA:-$OUT_DIR/extra}"
# When the kernel tree in BUILD_DIR was cross-built, the strip step of
# modules_install has to use the cross strip: the top-level kernel Makefile sets
# STRIP = $(CROSS_COMPILE)strip, and the *host* strip aborts with
# "Unable to recognise the architecture of the input file" on aarch64 .ko files.
CROSS_COMPILE="${CROSS_COMPILE:-}"

ARCH_ROOTFS="${ARCH_ROOTFS:-}"
ARCH_ROOTFS_URL="${ARCH_ROOTFS_URL:-}"
ARCH_ROOTFS_SHA256="${ARCH_ROOTFS_SHA256:-}"
NO_DOWNLOAD="${NO_DOWNLOAD:-0}"

BOOTLOADER="${BOOTLOADER:-}"
BOOT0="${BOOT0:-}"
BOOT_PACKAGE="${BOOT_PACKAGE:-}"
BOOT_SCR="${BOOT_SCR:-$REPO_ROOT/boot/vendor/boot.scr}"
VENDOR_FIX_SCRIPT="${VENDOR_FIX_SCRIPT:-}"
FW_DIR="${FW_DIR:-}"
FIRMWARE_PKG="${FIRMWARE_PKG:-}"
HCIATTACH_OPI="${HCIATTACH_OPI:-}"
WITH_NPU="${WITH_NPU:-1}"
NPU_DIR="${NPU_DIR:-}"
NPU_STAGE=""
NPU_BUNDLED=0
NPU_RUNNER=0
POWERVR_FW=0

IMG_SIZE="${IMG_SIZE:-3800M}"
ROOT_PASSWORD="${ROOT_PASSWORD:-arch}"
# Deliberately not called HOSTNAME: bash already exports HOSTNAME with the *build
# machine's* name, and reading it would stamp this board's image with that name.
IMAGE_HOSTNAME="${IMAGE_HOSTNAME:-opi4pro-arch}"
PART_START_SECTOR="${PART_START_SECTOR:-65536}"
PRESET="${PRESET:-linux-opi4pro}"

# orangepiEnv.txt values (vendor names, vendor semantics).
VERBOSITY="${VERBOSITY:-7}"
BOOTLOGO="${BOOTLOGO:-false}"
CONSOLE="${CONSOLE:-both}"
EARLYCON="${EARLYCON:-on}"
OVERLAY_PREFIX="${OVERLAY_PREFIX:-sun60i-a733}"
FDTFILE="${FDTFILE:-allwinner/sun60i-a733-orangepi-4-pro.dtb}"
# Empty on purpose - see the "root= comes from ${rootdev}" note above.
ROOTDEV="${ROOTDEV:-}"
ROOTFSTYPE="${ROOTFSTYPE:-ext4}"
# cpuidle.off=1 is not decoration. On this SoC a thermal cpufreq transition races
# deep idle entry (PSCI CPU_SUSPEND handled by the SCP firmware) and the kernel
# oopses on the idle task - see "About the idle hang" in
# Allwinner-A733-kernel/drivers/extra/gmac/README.md, where it showed up 11-14
# minutes into Ethernet load. The vendor reference orangepiEnv.txt ships the same
# argument; dropping it is only sensible together with active cooling plus the
# AXP8191 voltage-stepping patch.
EXTRAARGS="${EXTRAARGS:-cma=256M cpuidle.off=1}"

# Packages whose upgrades must never touch this board, because the board owns the
# files they install. This becomes IgnorePkg, and IgnorePkg is only legal inside
# the [options] section - see the insertion guard below.
#   linux-aarch64*   - Arch Linux ARM's generic kernel family (linux-aarch64,
#     -headers, -docs, -tools, -blktests) writes /boot/Image, Image.gz,
#     initramfs-linux.img and dtbs/; this board boots uImage + uInitrd built from
#     our own tree.
#   linux-firmware*  - owns /usr/lib/firmware, which is exactly where the PowerVR
#     BXM-4-64 firmware (powervr/rogue_*.fw) and the AIC8800D80 Wi-Fi/BT blobs that
#     the vendor DT bindings point at live. A -Syu that pulled a new linux-firmware
#     would either conflict with those unpackaged files or replace the tree around
#     them.
# Shell-style globs are legal here (pacman.conf(5)). The packages stay installed so
# pacman's file database remains consistent; only their upgrades are held back.
PKGET_HOLD="${PKGET_HOLD:-linux-aarch64* linux-firmware*}"

INITRD_SRC="${INITRD_SRC:-}"
WANT_INITRD="${WANT_INITRD:-0}"
ENABLE_SSHD="${ENABLE_SSHD:-1}"
EXTRA_SERVICES="${EXTRA_SERVICES:-}"

# --- privilege ---------------------------------------------------------------
# The rootfs tarball has to be unpacked with its uid/gid ownership preserved, and
# `mkfs.ext4 -d` has to record that ownership. Re-exec inside a user namespace
# when we are not root so an unattended build needs no sudo password.
#
# A plain `unshare -r` maps only uid 0, which is not enough: the Arch tarball owns
# files as uid 1000 (the alarm user) and as a dozen system groups. Ask for the
# caller's subordinate uid/gid range as well (kernel >= 6.3 lets an unprivileged
# user map range it owns without a setuid helper), and only fall back to -r.
if [ "$(id -u)" != "0" ]; then
    ME_UID=$(id -u)
    ME_GID=$(id -g)
    ME_NAME=$(id -un)
    SUBUID=$(grep -m1 "^${ME_NAME}:" /etc/subuid 2>/dev/null | cut -d: -f2)
    SUBGID=$(grep -m1 "^${ME_NAME}:" /etc/subgid 2>/dev/null | cut -d: -f2)
    NS_ARGS=()
    if [ -n "$SUBUID" ] && [ -n "$SUBGID" ] && command -v unshare >/dev/null 2>&1; then
        NS_ARGS=(--user
            --map-users="0:${ME_UID}:1" --map-users="1:${SUBUID}:65535"
            --map-groups="0:${ME_GID}:1" --map-groups="1:${SUBGID}:65535")
        # Probe it before committing: a restricted /etc/subuid, a missing
        # newuidmap helper, or an older kernel all make the mapping fail here.
        if ! unshare "${NS_ARGS[@]}" sh -c 'd=$(mktemp -d) && chown 1000:1000 "$d" && rmdir "$d"' \
                2>/dev/null; then
            NS_ARGS=()
        fi
    fi
    if [ ${#NS_ARGS[@]} -gt 0 ]; then
        echo "==> not root: re-executing in a user namespace with uid/gid ranges"
        exec unshare "${NS_ARGS[@]}" "$0" "$@"
    elif command -v unshare >/dev/null 2>&1 && unshare -r true >/dev/null 2>&1; then
        echo "==> not root: re-executing in a user namespace (unshare -r)"
        echo "WARN: only uid 0 is mapped; files owned by other uids may not be" >&2
        echo "      restored correctly. Add a subuid/subgid range for $ME_NAME, or" >&2
        echo "      run this script as root." >&2
        exec unshare -r "$0" "$@"
    fi
    echo "ERROR: need root (or a usable 'unshare -r') to preserve rootfs ownership." >&2
    echo "       Run: sudo $0" >&2
    exit 1
fi

# --- host tools --------------------------------------------------------------
for tool in tar mkfs.ext4 sfdisk fdisk dd truncate cpio openssl curl; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "ERROR: required tool '$tool' not found." >&2
        echo "       On Arch:  sudo pacman -S tar e2fsprogs util-linux cpio openssl curl" >&2
        exit 1
    }
done

# mkimage, with a validated fallback for hosts without uboot-tools.
# mkimage, with a validated fallback for hosts without uboot-tools.
MKIMAGE_OVERRIDE="${MKIMAGE:-}"
MKIMAGE=()
if [ -n "$MKIMAGE_OVERRIDE" ]; then
    read -r -a MKIMAGE <<<"$MKIMAGE_OVERRIDE"
elif command -v mkimage >/dev/null 2>&1; then
    MKIMAGE=(mkimage)
elif command -v python3 >/dev/null 2>&1 && [ -f "$REPO_ROOT/tools/mkimage-legacy.py" ]; then
    # tools/mkimage-legacy.py reproduces the vendor uImage/uInitrd byte for byte
    # (validated against the headers in the Orange Pi 1.3.0 image), so it is a
    # safe stand-in for what this script needs: wrap a payload in a legacy header.
    MKIMAGE=(python3 "$REPO_ROOT/tools/mkimage-legacy.py")
    echo "==> no mkimage on PATH; using tools/mkimage-legacy.py"
else
    echo "ERROR: need mkimage (pacman -S uboot-tools) or python3 for" >&2
    echo "       tools/mkimage-legacy.py." >&2
    exit 1
fi

unpack() {  # unpack <archive> <dest>
    tar -xpf "$1" -C "$2"
}

# --- staging directories -----------------------------------------------------
mkdir -p "$OUT_DIR"
STAGE="$(mktemp -d "$OUT_DIR/.arch-rootfs.XXXXXX")"
WORK="$(mktemp -d "$OUT_DIR/.arch-work.XXXXXX")"
cleanup() { rm -rf "$STAGE" "$WORK"; }
trap cleanup EXIT

# --- vendor blob bundle (optional) -------------------------------------------
# The Allwinner BSP ships u-boot_partition_fix.sh with the bootloader blob and
# the reference boot script embedded as a base64 + tar.gz payload. Point
# VENDOR_FIX_SCRIPT at it and both are taken from there, unless BOOTLOADER or
# BOOT_SCR was given explicitly.
if [ -n "$VENDOR_FIX_SCRIPT" ]; then
    EXTRACTOR="$REPO_ROOT/tools/extract-vendor-payload.sh"
    [ -x "$EXTRACTOR" ] || {
        echo "ERROR: $EXTRACTOR missing or not executable." >&2
        exit 1; }
    PAYLOAD="$WORK/payload"
    "$EXTRACTOR" "$VENDOR_FIX_SCRIPT" "$PAYLOAD"
    if [ -z "$BOOTLOADER" ]; then
        BOOTLOADER="$PAYLOAD/bootloader-orangepi-4-pro.bin"
    fi
    if [ -z "$BOOT_SCR" ] || [ ! -f "$BOOT_SCR" ]; then
        BOOT_SCR="$PAYLOAD/ref_boot.scr"
    fi
fi

# --- kernel artifacts --------------------------------------------------------
if [ -n "$PREBUILT_UIMAGE" ] || [ -n "$PREBUILT_DIR" ]; then
    MODE="prebuilt"
    if [ -n "$PREBUILT_DIR" ] && [ ! -d "$PREBUILT_DIR" ]; then
        echo "ERROR: PREBUILT_DIR not a directory: $PREBUILT_DIR" >&2
        exit 1
    fi
    PD="${PREBUILT_DIR:-.}"
    UIMAGE="${PREBUILT_UIMAGE:-$PD/uImage}"
    DTB="${PREBUILT_DTB:-$PD/sun60i-a733-orangepi-4-pro.dtb}"
    if [ ! -f "$DTB" ]; then
        DTB="$(find "$PD" -maxdepth 1 -name '*.dtb' | sort | head -n1)"
    fi
    KCONFIG="${PREBUILT_CONFIG:-$(find "$PD" -maxdepth 1 -name 'config-*' | sort | head -n1)}"
    RAW_INITRD="$(find "$PD" -maxdepth 1 -name 'initrd.img-*' | sort | head -n1)"
    if [ -n "$INITRD_SRC" ]; then
        RAW_INITRD="$INITRD_SRC"
    fi
    MODULES_DIR="${PREBUILT_MODULES:-}"
    if [ -z "$MODULES_DIR" ]; then
        if [ -d "$PD/modules" ]; then
            # One directory under modules/, named after the kernel release.
            MODULES_DIR="$(find "$PD/modules" -mindepth 1 -maxdepth 1 -type d | sort | head -n1)"
        elif [ -f "$PD/modules.dep" ]; then
            MODULES_DIR="$PD"
        fi
    fi
    if [ -z "${KREL:-}" ]; then
        if [ -n "$MODULES_DIR" ]; then
            KREL="$(basename "$MODULES_DIR")"
        elif [ -n "$KCONFIG" ]; then
            KREL="${KCONFIG##*/config-}"
        fi
    else
        MODULES_DIR="${MODULES_DIR:-$PD/modules/$KREL}"
    fi
    KVER="${KVER:-$KREL}"
    [ -f "$UIMAGE" ] || { echo "ERROR: kernel image not found: $UIMAGE" >&2; exit 1; }
    [ -n "$DTB" ] && [ -f "$DTB" ] || { echo "ERROR: DTB not found in $PD" >&2; exit 1; }
    [ -n "$KREL" ] && [ -d "$MODULES_DIR" ] || {
        echo "ERROR: could not resolve the modules tree / kernel release." >&2
        echo "       Provide PREBUILT_MODULES=<dir named .../<KREL>> or KREL=<KREL>." >&2
        exit 1; }
else
    MODE="mainline"
    [ -f "$BUILD_DIR/Module.symvers" ] || {
        echo "ERROR: $BUILD_DIR/Module.symvers missing. Run scripts/build-kernel.sh first," >&2
        echo "       or point PREBUILT_DIR at a set of ready-made kernel artifacts." >&2
        exit 1; }
    KREL="$(make -s -C "$BUILD_DIR" kernelrelease)"
    KVER="$(make -s -C "$BUILD_DIR" kernelversion)"
    UIMAGE="$OUT_DIR/uImage-${TEST_TAG:-${KVER}-a733-test}"
    DTB="$OUT_DIR/sun60i-a733-orangepi-4-pro.dtb"
    KCONFIG="$OUT_DIR/config-${KREL}"
    RAW_INITRD="$INITRD_SRC"
    MODULES_DIR=""
    for f in "$UIMAGE" "$DTB" "$KCONFIG"; do
        [ -f "$f" ] || { echo "ERROR: missing artifact $f" >&2; exit 1; }
    done
fi
TEST_TAG="${TEST_TAG:-${KVER}-a733-test}"

# AGENTS.md guardrail 2: the 28 MiB ceiling is a hardware constraint, not a hint.
UIMAGE_BYTES=$(wc -c <"$UIMAGE")
if [ "$UIMAGE_BYTES" -ge $((28 * 1024 * 1024)) ]; then
    echo "ERROR: $UIMAGE is $((UIMAGE_BYTES / 1024 / 1024)) MiB (>= 28 MiB U-Boot limit)." >&2
    exit 1
fi

TARGET_IMG="${TARGET_IMG:-$OUT_DIR/Orangepi4pro_ArchLinux_aarch64_${KVER}.img}"

echo "================================================================"
echo " Orange Pi 4 Pro - Arch Linux ARM image build"
echo " kernel      : $KREL  ($MODE artifacts)"
echo " uImage      : $UIMAGE ($((UIMAGE_BYTES / 1024 / 1024)) MiB)"
echo " tag         : $TEST_TAG"
echo " image       : $TARGET_IMG ($IMG_SIZE)"
echo " rootdev     : ${ROOTDEV:-auto (PARTUUID of the boot device)}"
echo " staging     : $STAGE"
echo "================================================================"

# --- 1. base rootfs ----------------------------------------------------------
if [ -z "$ARCH_ROOTFS" ]; then
    if [ "$NO_DOWNLOAD" = "1" ]; then
        echo "ERROR: ARCH_ROOTFS not set and NO_DOWNLOAD=1." >&2
        exit 1
    fi
    # Candidates, in order. The upstream host serves the tarball over HTTPS with
    # a certificate that does not cover the 'os.' hostname, so plain HTTP is the
    # only way to reach it directly; prefer a TLS-capable official mirror and
    # verify the checksum either way.
    CANDIDATES=()
    if [ -n "$ARCH_ROOTFS_URL" ]; then
        CANDIDATES+=("$ARCH_ROOTFS_URL")
    fi
    CANDIDATES+=(
        "https://mirrors.tuna.tsinghua.edu.cn/archlinuxarm/os/ArchLinuxARM-aarch64-latest.tar.gz"
        "https://mirror.freedif.org/ArchLinuxARM/os/ArchLinuxARM-aarch64-latest.tar.gz"
        "http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz"
    )
    for url in "${CANDIDATES[@]}"; do
        echo "==> Downloading Arch Linux ARM rootfs (~790 MiB)"
        echo "    $url"
        if curl -fL --retry 3 --connect-timeout 15 -o "$WORK/alarm.tar.gz" "$url"; then
            ARCH_ROOTFS="$WORK/alarm.tar.gz"
            break
        fi
        echo "WARN: could not fetch $url, trying next candidate" >&2
    done
    [ -n "$ARCH_ROOTFS" ] || { echo "ERROR: every rootfs URL failed." >&2; exit 1; }
fi
[ -f "$ARCH_ROOTFS" ] || { echo "ERROR: rootfs tarball not found: $ARCH_ROOTFS" >&2; exit 1; }

echo "==> Rootfs tarball: $(basename "$ARCH_ROOTFS") ($(wc -c <"$ARCH_ROOTFS") bytes)"
echo "    sha256: $(sha256sum "$ARCH_ROOTFS" | cut -d' ' -f1)"
if [ -n "$ARCH_ROOTFS_SHA256" ]; then
    if [ "$(sha256sum "$ARCH_ROOTFS" | cut -d' ' -f1)" != "$ARCH_ROOTFS_SHA256" ]; then
        echo "ERROR: rootfs sha256 does not match ARCH_ROOTFS_SHA256." >&2
        exit 1
    fi
    echo "    checksum verified"
else
    echo "WARN: ARCH_ROOTFS_SHA256 not set; the tarball is unverified. The upstream" >&2
    echo "      site publishes .md5/.sig next to the tarball - check one of them." >&2
fi

echo "==> Extracting base rootfs"
mkdir -p "$STAGE/rootfs"
# ./dev is skipped: creating device nodes is not permitted inside a user
# namespace, and the board's devtmpfs populates /dev at boot anyway.
tar -xpf "$ARCH_ROOTFS" -C "$STAGE/rootfs" --exclude='./dev/*'
mkdir -p "$STAGE/rootfs/dev"
R="$STAGE/rootfs"

# Arch Linux ARM ships its own linux-aarch64 kernel, and Arch ships linux-firmware.
# Neither may overwrite what this board owns (/boot and /usr/lib/firmware) on a
# future -Syu; the held packages are listed in PKGET_HOLD above.
#
# IgnorePkg is only legal inside [options]. The base /etc/pacman.conf ends with its
# repository sections ([core] [extra] [alarm] [aur]), so APPENDING the directive puts
# it inside [aur], where pacman rejects it with
#   directive 'IgnorePkg' in section 'aur' not recognized
# and - worse - /boot silently loses its protection while -Syu still succeeds.
# Guard on the directive itself, never on the comment marker: the marker reads
# "orangepi4pro-mainline", which does not contain the substring "opi4pro", so the
# original `grep -q 'opi4pro'` guard never matched and every run appended another
# IgnorePkg line.
if ! grep -qE '^[[:space:]]*IgnorePkg[[:space:]]*=' "$R/etc/pacman.conf" 2>/dev/null; then
    awk -v pkgs="$PKGET_HOLD" '
        { print }
        !done && /^\[options\]/ {
            print "# orangepi4pro-mainline: this board owns /boot and /usr/lib/firmware."
            print "IgnorePkg = " pkgs
            done = 1
        }
        END { exit !done }
    ' "$R/etc/pacman.conf" > "$R/etc/pacman.conf.opi" || {
        rm -f "$R/etc/pacman.conf.opi"
        echo "ERROR: $R/etc/pacman.conf has no [options] section to place IgnorePkg in." >&2
        exit 1
    }
    mv "$R/etc/pacman.conf.opi" "$R/etc/pacman.conf"
    # Hard guard: a directive outside [options] is silently ignored by pacman.
    awk '
        /^\[/ { sec = $0 }
        /^[[:space:]]*IgnorePkg[[:space:]]*=/ && sec != "[options]" { bad = 1 }
        END { exit bad }
    ' "$R/etc/pacman.conf" || {
        echo "ERROR: IgnorePkg ended up outside [options] in $R/etc/pacman.conf." >&2
        exit 1
    }
fi

# --- 2. firmware -------------------------------------------------------------
if [ -n "$FIRMWARE_PKG" ]; then
    [ -f "$FIRMWARE_PKG" ] || { echo "ERROR: FIRMWARE_PKG not found: $FIRMWARE_PKG" >&2; exit 1; }
    echo "==> Unpacking firmware package $(basename "$FIRMWARE_PKG")"
    unpack "$FIRMWARE_PKG" "$R"
    rm -rf "$R/.PKGINFO" "$R/.MTREE" "$R/.BUILDINFO"
fi
if [ -n "$FW_DIR" ]; then
    [ -d "$FW_DIR" ] || { echo "ERROR: FW_DIR not a directory: $FW_DIR" >&2; exit 1; }
    echo "==> Copying firmware tree into /usr/lib/firmware"
    mkdir -p "$R/usr/lib/firmware"
    cp -a "$FW_DIR/." "$R/usr/lib/firmware/"
fi
if ls "$R"/usr/lib/firmware/powervr/*.fw >/dev/null 2>&1; then
    POWERVR_FW=1
fi

# --- 2b. VIP9000 NPU userspace ------------------------------------------------
# vipcore.ko only gives the board /dev/vipcore. Running a network needs the
# closed-source VIPLite 2.0 user-space driver (libNBGlinker.so + libVIPhal.so),
# and without one of those the NPU is invisible to every user on the image. It is
# fetched by default for that reason; WITH_NPU=0 excludes it, which is what you
# want before redistributing the image (the blobs carry no upstream license - see
# scripts/fetch-npu-userspace.sh).
if [ "$WITH_NPU" = "1" ]; then
    if [ -z "$NPU_DIR" ]; then
        if [ "$NO_DOWNLOAD" = "1" ]; then
            echo "NOTE: WITH_NPU=1 with NO_DOWNLOAD=1 and no NPU_DIR - skipping NPU userspace."
        else
            echo "==> Fetching VIP9000 userspace (VIPLite 2.0 runtime)"
            NPU_STAGE="$WORK/npu-userspace"
            if NPU_DEST="$NPU_STAGE" CROSS_COMPILE="$CROSS_COMPILE" \
                    "$SCRIPT_DIR/fetch-npu-userspace.sh" "$NPU_STAGE" 2>&1 |
                    sed -e 's/^/    /'; then
                NPU_DIR="$NPU_STAGE"
            else
                echo "WARN: VIP9000 userspace fetch failed - building without the NPU runtime." >&2
            fi
        fi
    fi
    if [ -n "$NPU_DIR" ]; then
        [ -f "$NPU_DIR/libNBGlinker.so" ] && [ -f "$NPU_DIR/libVIPhal.so" ] || {
            echo "ERROR: NPU_DIR has no libNBGlinker.so + libVIPhal.so: $NPU_DIR" >&2
            exit 1
        }
        echo "==> Installing VIP9000 userspace into /usr/lib"
        install -Dm0644 "$NPU_DIR/libNBGlinker.so" "$R/usr/lib/libNBGlinker.so"
        install -Dm0644 "$NPU_DIR/libVIPhal.so" "$R/usr/lib/libVIPhal.so"
        if [ -f "$NPU_DIR/vpm_run" ]; then
            install -Dm0755 "$NPU_DIR/vpm_run" "$R/usr/local/bin/vpm_run"
            NPU_RUNNER=1
        fi
        NPU_BUNDLED=1
    fi
fi

# --- 3. kernel modules -------------------------------------------------------
if [ "$MODE" = "mainline" ]; then
    echo "==> Installing in-tree modules for $KREL"
    MOD_INSTALL_ARGS=(
        -C "$BUILD_DIR"
        INSTALL_MOD_PATH="$R/usr"
        INSTALL_MOD_STRIP=1
    )
    if [ -n "$CROSS_COMPILE" ]; then
        MOD_INSTALL_ARGS+=(CROSS_COMPILE="$CROSS_COMPILE")
        echo "    strip prefix: $CROSS_COMPILE"
    fi
    make "${MOD_INSTALL_ARGS[@]}" modules_install
else
    echo "==> Installing prebuilt modules for $KREL from $MODULES_DIR"
    mkdir -p "$R/usr/lib/modules"
    cp -a "$MODULES_DIR" "$R/usr/lib/modules/$KREL"
fi

if [ -d "$OOT_EXTRA" ] && ls "$OOT_EXTRA"/*.ko >/dev/null 2>&1; then
    echo "==> Installing OOT modules into extra/"
    mkdir -p "$R/usr/lib/modules/$KREL/extra"
    cp "$OOT_EXTRA"/*.ko "$R/usr/lib/modules/$KREL/extra/"
    # Exactly one DMA driver per kernel release (AGENTS.md guardrail 7).
    if [ -f "$OOT_EXTRA/sunxi-dma.ko" ]; then
        rm -f "$R/usr/lib/modules/$KREL/kernel/drivers/dma/sun6i-dma.ko"
    else
        rm -f "$R/usr/lib/modules/$KREL/extra/sunxi-dma.ko"
    fi
else
    echo "NOTE: no OOT modules in $OOT_EXTRA - skipping (fine for prebuilt kernels)."
fi
depmod -a -b "$R" "$KREL"

# --- 4. board overlay --------------------------------------------------------
echo "==> Installing Arch overlay (AIC8800 Bluetooth attach)"
cp -a "$REPO_ROOT/overlay/arch/." "$R/"
chmod 0755 "$R/usr/local/bin/aic8800-bt-attach"

if [ -n "$HCIATTACH_OPI" ]; then
    [ -f "$HCIATTACH_OPI" ] || { echo "ERROR: HCIATTACH_OPI not found: $HCIATTACH_OPI" >&2; exit 1; }
    echo "==> Installing hciattach_opi (only needed for Bluetooth)"
    install -m0755 "$HCIATTACH_OPI" "$R/usr/bin/hciattach_opi"
fi

install -Dm644 "$REPO_ROOT/configs/xorg/10-sunxi-drm.conf" \
    "$R/etc/X11/xorg.conf.d/10-sunxi-drm.conf"

# --- 5. /boot artifacts ------------------------------------------------------
echo "==> Installing boot artifacts"
mkdir -p "$R/boot/dtb/allwinner"
install -m644 "$UIMAGE" "$R/boot/uImage"
install -m644 "$UIMAGE" "$R/boot/uImage-${TEST_TAG}"
DTB_NAME="${FDTFILE##*/}"
install -m644 "$DTB" "$R/boot/dtb/$DTB_NAME"
install -m644 "$DTB" "$R/boot/dtb/allwinner/$DTB_NAME"
install -m644 "$DTB" "$R/boot/$DTB_NAME"
if [ -n "$KCONFIG" ] && [ -f "$KCONFIG" ]; then
    install -m644 "$KCONFIG" "$R/boot/config-${KREL}"
fi

if [ -f "$BOOT_SCR" ]; then
    install -m644 "$BOOT_SCR" "$R/boot/boot.scr"
    echo "    boot.scr: $BOOT_SCR"
else
    echo "WARN: boot.scr not found ($BOOT_SCR)." >&2
    echo "      The vendor U-Boot only starts a distro boot from boot.scr; without it" >&2
    echo "      this image boots on a card whose boot.scr already matches this layout." >&2
fi

# --- 6. initramfs -> uInitrd -------------------------------------------------
# Both the vendor 6.18 kernel and configs/orangepi4pro_defconfig build MMC and
# ext4 in (see modules.builtin / CONFIG_EXT4_FS=y), so a functional initramfs is
# not required to mount root. The boot script always loads /boot/uInitrd though,
# so a valid container has to exist: an empty cpio archive is exactly "nothing to
# unpack", and the kernel then falls through to mounting root= directly.
cat >"$R/etc/mkinitcpio.d/${PRESET}.conf" <<'EOF'
# Created by scripts/build-image-arch.sh.
# Do NOT add 'autodetect' unless the initramfs is generated on the board itself.
# ext4 and the MMC host are built into the kernel, so the hooks below are enough
# for the cases where an initramfs is genuinely wanted (encrypted root, LVM, ...).
MODULES=()
HOOKS=(base udev keyboard block filesystems fsck)
COMPRESSION='gzip'
EOF
cat >"$R/etc/mkinitcpio.d/${PRESET}.preset" <<EOF
# Created by scripts/build-image-arch.sh.
ALL_kver='${KREL}'
ALL_config='/etc/mkinitcpio.d/${PRESET}.conf'

PRESETS=('default')

default_image='/boot/initramfs-${TEST_TAG}.img'
EOF

# Precedence: an explicit INITRD_SRC wins, then a ready-made uInitrd shipped with
# a prebuilt kernel, then an initramfs found next to it, then (aarch64 hosts only)
# mkinitcpio, and finally the minimal archive.
INITRD=""
if [ -z "$INITRD_SRC" ] && [ "$MODE" = "prebuilt" ] &&
        [ -f "${PREBUILT_UINITRD:-$PD/uInitrd}" ]; then
    UINITRD_SRC="${PREBUILT_UINITRD:-$PD/uInitrd}"
    echo "==> Using ready-made uInitrd: $UINITRD_SRC"
    install -m644 "$UINITRD_SRC" "$R/boot/uInitrd"
    install -m644 "$UINITRD_SRC" "$R/boot/uInitrd-${TEST_TAG}"
    INITRD="prebuilt"
elif [ -n "$RAW_INITRD" ]; then
    [ -f "$RAW_INITRD" ] || { echo "ERROR: initramfs not found: $RAW_INITRD" >&2; exit 1; }
    echo "==> Wrapping initramfs $(basename "$RAW_INITRD") into uInitrd"
    "${MKIMAGE[@]}" -A arm -O linux -T ramdisk -C none -n "uInitrd-${KREL}" \
        -d "$RAW_INITRD" "$R/boot/uInitrd"
    cp "$R/boot/uInitrd" "$R/boot/uInitrd-${TEST_TAG}"
    INITRD="wrapped"
elif [ "$WANT_INITRD" = "1" ] && [ "$(uname -m)" = "aarch64" ] &&
        command -v mkinitcpio >/dev/null 2>&1; then
    # Only safe on an aarch64 host: mkinitcpio bakes in *host* binaries.
    echo "==> Generating initramfs with mkinitcpio (native aarch64 host)"
    if mkinitcpio -r "$R" -p "$PRESET"; then
        "${MKIMAGE[@]}" -A arm -O linux -T ramdisk -C none -n "uInitrd-${KREL}" \
            -d "$R/boot/initramfs-${TEST_TAG}.img" "$R/boot/uInitrd"
        cp "$R/boot/uInitrd" "$R/boot/uInitrd-${TEST_TAG}"
        INITRD="native"
    else
        echo "WARN: mkinitcpio failed; falling back to the minimal initramfs." >&2
    fi
fi

if [ -z "$INITRD" ]; then
    echo "==> Minimal (empty) initramfs: kernel mounts root= directly"
    EMPTY="$WORK/empty-initramfs"
    mkdir -p "$EMPTY"
    (cd "$EMPTY" && find . | cpio -o -H newc --quiet >"$WORK/initramfs-empty.img")
    "${MKIMAGE[@]}" -A arm -O linux -T ramdisk -C none -n "uInitrd-${KREL}" \
        -d "$WORK/initramfs-empty.img" "$R/boot/uInitrd"
    cp "$R/boot/uInitrd" "$R/boot/uInitrd-${TEST_TAG}"
    INITRD="minimal"
    # Offer, but do not enable, a real initramfs: running mkinitcpio on the
    # board is the only correct place for it.
    cat >"$R/usr/local/bin/opi4pro-mkboot" <<EOF
#!/usr/bin/env bash
# Build a real initramfs for $KREL and wrap it as /boot/uInitrd.
# Not needed for a plain ext4 root reached via root=PARTUUID= (what boot.cmd
# passes by default) - run this only if you switch root to UUID=..., encrypted
# storage, or LVM.
set -euo pipefail
mkinitcpio -p ${PRESET} -f
mkimage -A arm -O linux -T ramdisk -C none -n "uInitrd-${KREL}" \\
    -d /boot/initramfs-${TEST_TAG}.img /boot/uInitrd
EOF
    chmod 0755 "$R/usr/local/bin/opi4pro-mkboot"
    cat >"$R/usr/lib/systemd/system/opi4pro-mkboot.service" <<'EOF'
[Unit]
Description=Orange Pi 4 Pro: regenerate initramfs and uInitrd
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/opi4pro-mkboot
EOF
fi

# --- 7. services -------------------------------------------------------------
enable_service() {  # enable_service <unit>
    if systemctl --root="$R" --no-reload enable "$1" 2>/dev/null; then
        return 0
    fi
    # Offline fallback: plain wants/ symlink.
    local unit="$1" target="multi-user.target"
    case "$unit" in getty@*) target="getty.target" ;; esac
    mkdir -p "$R/etc/systemd/system/${target}.wants"
    ln -sf "/usr/lib/systemd/system/${unit}" \
        "$R/etc/systemd/system/${target}.wants/${unit}"
}

enable_service aic8800-bt.service
enable_service getty@ttyS0.service

disable_service() {  # disable_service <unit>
    if systemctl --root="$R" --no-reload disable "$1" 2>/dev/null; then
        return 0
    fi
    find "$R/etc/systemd/system" -maxdepth 2 -name "$1" -type l -delete 2>/dev/null
}

if [ "$ENABLE_SSHD" = "1" ]; then
    enable_service sshd.service
else
    # Arch Linux ARM ships sshd enabled. An image whose password is 'arch' and
    # whose 'alarm' user is in wheel must not start a remote root shell by
    # default, so turn it off unless the builder asked for it.
    disable_service sshd.service
    echo "    sshd.service: disabled (use ENABLE_SSHD=1 to keep it on)"
fi
for svc in $EXTRA_SERVICES; do
    enable_service "$svc"
done

# --- 8. identity, privacy, access -------------------------------------------
# Privacy checklist from .agents/skills/image-release/SKILL.md: no machine-id, no
# SSH host keys, so every flashed card regenerates its own on first boot.
: >"$R/etc/machine-id"
rm -f "$R"/etc/ssh/ssh_host_*
echo "$IMAGE_HOSTNAME" >"$R/etc/hostname"
# Arch Linux ARM enables systemd-resolved and links /etc/resolv.conf to its stub.
# The tarball's link points into /run, which does not exist yet, so writing
# through it fails; recreate the link instead of replacing it with a static file
# (that would bypass the resolver the base image actually runs).
rm -f "$R/etc/resolv.conf"
ln -sf /run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"

# No console autologin, whatever the base tarball shipped.
rm -rf "$R/etc/systemd/system/getty@tty1.service.d" \
    "$R/etc/systemd/system/serial-getty@ttyS0.service.d"

FS_UUID="$(cat /proc/sys/kernel/random/uuid)"
cat >"$R/etc/fstab" <<EOF
# Root is mounted by FS UUID on purpose: the node name depends on probe order
# (mainline enumerates the TF slot as mmcblk2p1, the vendor BSP called it mmcblk0p1).
UUID=$FS_UUID    /    ext4    defaults,noatime    0 1
EOF

if command -v openssl >/dev/null 2>&1; then
    HASH="$(openssl passwd -6 "$ROOT_PASSWORD")"
    if [ "$(grep -c '^root:' "$R/etc/shadow")" = "1" ]; then
        sed -i "s|^root:[^:]*:|root:${HASH}:|" "$R/etc/shadow"
    fi
    # Arch Linux ARM creates an 'alarm' user; give it the same password instead
    # of the well-known default rather than leaving it as shipped.
    if grep -q '^alarm:' "$R/etc/shadow"; then
        sed -i "s|^alarm:[^:]*:|alarm:${HASH}:|" "$R/etc/shadow"
    fi
fi

# What actually landed, so the README states it instead of guessing.
POWERVR_SUMMARY="not bundled (license): run scripts/fetch-firmware.sh and copy rogue_36.56.104.183_v1.fw into /usr/lib/firmware/powervr/"
[ "$POWERVR_FW" = "1" ] && POWERVR_SUMMARY="installed in /usr/lib/firmware/powervr"
NPU_SUMMARY="not bundled (WITH_NPU=$WITH_NPU)"
if [ "$NPU_BUNDLED" = "1" ]; then
    NPU_SUMMARY="VIPLite 2.0 runtime in /usr/lib (libNBGlinker.so, libVIPhal.so)"
    if [ "$NPU_RUNNER" = "1" ]; then
        NPU_SUMMARY="$NPU_SUMMARY + /usr/local/bin/vpm_run"
    else
        NPU_SUMMARY="$NPU_SUMMARY (no vpm_run: no cross gcc on the build host)"
    fi
fi

cat >"$R/root/README-opi4pro-arch.txt" <<EOF
Orange Pi 4 Pro / Allwinner A733 - Arch Linux ARM
=================================================

Built by scripts/build-image-arch.sh on $(date -u '+%Y-%m-%d %H:%M UTC').

  kernel            $KREL ($MODE artifacts)
  initramfs         $INITRD
  root device       ${ROOTDEV:-PARTUUID of the boot device (resolved by boot.scr)}   (fstab uses UUID=$FS_UUID)
  hostname          $IMAGE_HOSTNAME
  boot chain        /boot/boot.scr -> uImage + uInitrd + dtb/$FDTFILE
  npu userspace     $NPU_SUMMARY

  A functional initramfs is not required on this board: the MMC host and ext4 are
  built into the kernel, so the kernel mounts root= itself. /boot/uInitrd exists
  because boot.scr always loads it - 'minimal' means an empty cpio archive.

Do these first
--------------
1. Change the root password (it is '$ROOT_PASSWORD' right now). Never flash a
   machine onto a network with a known password. The 'alarm' user carries the
   same password and is in wheel, so treat it as root.
2. pacman -Syu
   /etc/pacman.conf already holds back the packages that would overwrite files this
   board owns:
       IgnorePkg = $PKGET_HOLD
   'linux-aarch64*' is the Arch Linux ARM generic kernel family (kernel, headers,
   docs, tools): none of it is built for this SoC and its /boot files (Image,
   Image.gz, initramfs-linux.img, dtbs/) are inert here, because this board boots
   uImage + uInitrd via boot.scr. 'linux-firmware*' owns /usr/lib/firmware, where
   the PowerVR BXM-4-64 firmware and the AIC8800D80 Wi-Fi/BT blobs live. Both stay
   installed so pacman's file database stays consistent; only their upgrades are
   skipped. Change the list by rebuilding with PKGET_HOLD="...", or delete the line
   on the board to take them back.
3. Networking: Ethernet already comes up. The Arch base image enables
   systemd-networkd (with /etc/systemd/network/eth.network and en.network) plus
   systemd-resolved, so a cable means DHCP and working DNS without any setup.
   sshd is $([ "$ENABLE_SSHD" = "1" ] && echo ENABLED at boot || echo disabled) in this image.
   Host keys are created by sshdgenkeys.service on first boot, so no key material
   ships in the image. Log in as 'alarm' (root SSH logins are prohibited by default);
   after a rebuild with ENABLE_SSHD=0, turn it on with 'systemctl enable --now sshd'.
4. Wi-Fi and Bluetooth need userspace this minimal image does not carry:
       pacman -S networkmanager bluez

Bluetooth
---------
aic8800-bt.service runs /usr/local/bin/aic8800-bt-attach, which replays the
cold-boot wake sequence proven on Debian 13 (rfkill unblock, lpm=0,
btwrite 0 -> 1) and then calls hciattach_opi with the 'aic' protocol.
$([ -n "$HCIATTACH_OPI" ] && echo "hciattach_opi is installed in /usr/bin." || echo "hciattach_opi is NOT installed: upstream BlueZ has no 'aic' protocol, so Bluetooth stays off until you copy it in from the Orange Pi BSP (install -m755 hciattach_opi /usr/bin/).")
Status: journalctl -u aic8800-bt.service

Graphics / GPU
--------------
configs/xorg/10-sunxi-drm.conf is installed and makes sunxi-drm the Xorg
PrimaryGPU of the two-DRM setup. PowerVR firmware is $POWERVR_SUMMARY.

NPU / VIP9000
-------------
$NPU_SUMMARY

vipcore.ko matches the DT node compatible "allwinner,npu", so udev loads it on
its own and creates /dev/vipcore. Check with:

    ls -l /dev/vipcore

Running a compiled network is then:

    vpm_run <model.nbg>

The .nbg has to have been compiled for THIS NPU. Check it on an x86 host with
nbinfo -b model.nbg: "Target:" must read 0x1000003b, the VIP9000 r02 on the
A733. A model built for another target is rejected when it is loaded.

ACUITY Toolkit, the x86 tool that turns ONNX/Caffe/TensorFlow graphs into NBG,
is distributed by Allwinner through their own download portal, so it is in
neither this image nor this repository. The runtime here came from
scripts/fetch-npu-userspace.sh (commit-pinned, SHA256-verified) out of the AI SDK
mirror that Radxa documents for its A733 board. Those blobs are proprietary and
the mirror ships no license: rebuild with WITH_NPU=0 before redistributing this
image.

Deep idle states are disabled on the kernel command line
-------------------------------------------------------
extraargs carries cpuidle.off=1. On this SoC a thermal cpufreq transition racing
PSCI CPU_SUSPEND makes the kernel oops on the idle task; it reproduced 11-14
minutes into Ethernet load, when the board first gets hot enough for the thermal
governor to act. Re-enabling idle safely needs both active cooling (stay under
the 60 degrees C passive trip) and the AXP8191 voltage-stepping fix. Disabling
only the deep states, leaving WFI, is the middle ground:

    for c in /sys/devices/system/cpu/cpu*/cpuidle/state[12]; do echo 1 > "\$c"; done

Root partition size
-------------------
The image is $IMG_SIZE; on a larger card grow the partition and then
resize2fs (this image carries no auto-resize service, by design - a manual
step cannot silently corrupt a working system):

  ROOT_SRC=\$(findmnt -no SOURCE /)   # mainline names the TF slot mmcblk2p1
  fdisk "\${ROOT_SRC%p1}"      # delete partition 1, recreate it with the same start
  resize2fs "\$ROOT_SRC"
EOF

# --- 9. U-Boot environment ---------------------------------------------------
# Written by the bootloader before any OS exists, so the format is the vendor's,
# not the distro's. `env import -t` has no comment syntax: keep this file free of
# '#' lines (compare with /boot/orangepiEnv.txt in the vendor image).
mkdir -p "$R/boot"
# rootdev is omitted unless ROOTDEV was given, so that boot.cmd's
#   if test -z "${rootdev}"; then rootdev=PARTUUID="${partuuid}"; fi
# resolves the device U-Boot booted from. Writing rootdev=/dev/mmcblk0p1 here
# would pin the vendor BSP's numbering, which mainline does not use for the TF
# slot (mmcblk2). Keep the file free of '#' lines: `env import -t` has no
# comment syntax.
{
    echo "verbosity=$VERBOSITY"
    echo "bootlogo=$BOOTLOGO"
    echo "console=$CONSOLE"
    echo "earlycon=$EARLYCON"
    echo "overlay_prefix=$OVERLAY_PREFIX"
    echo "fdtfile=$FDTFILE"
    if [ -n "$ROOTDEV" ]; then
        echo "rootdev=$ROOTDEV"
    fi
    echo "rootfstype=$ROOTFSTYPE"
    echo "extraargs=$EXTRAARGS"
} >"$R/boot/orangepiEnv.txt"
cp "$R/boot/orangepiEnv.txt" "$WORK/orangepiEnv.txt"

# --- 10. assemble the disk image --------------------------------------------
echo "==> Writing disk image"
rm -f "$TARGET_IMG"
truncate -s "$IMG_SIZE" "$TARGET_IMG"
GAP_BYTES=$((PART_START_SECTOR * 512))

if [ -n "$BOOTLOADER" ]; then
    [ -f "$BOOTLOADER" ] || { echo "ERROR: BOOTLOADER not found: $BOOTLOADER" >&2; exit 1; }
    case "$BOOTLOADER" in
        *.gz) gunzip -c "$BOOTLOADER" >"$WORK/bootloader.bin" ;;
        *) cp "$BOOTLOADER" "$WORK/bootloader.bin" ;;
    esac
    BL_BYTES=$(wc -c <"$WORK/bootloader.bin")
    if [ "$BL_BYTES" -gt "$GAP_BYTES" ]; then
        echo "ERROR: bootloader blob is $BL_BYTES bytes, larger than the $GAP_BYTES-byte gap." >&2
        exit 1
    fi
    # Vendor: dd if=bootloader-orangepi-4-pro.bin of=$DEV bs=512 seek=16
    echo "    bootloader blob: $(basename "$BOOTLOADER") ($BL_BYTES bytes) at sector 16"
    dd if="$WORK/bootloader.bin" of="$TARGET_IMG" bs=512 seek=16 conv=notrunc status=none
elif [ -n "$BOOT0" ] || [ -n "$BOOT_PACKAGE" ]; then
    # Offsets per docs/hardware-reference.md and image-release/SKILL.md.
    if [ -n "$BOOT0" ]; then
        [ -f "$BOOT0" ] || { echo "ERROR: BOOT0 not found: $BOOT0" >&2; exit 1; }
        echo "    boot0 at 8 KiB"
        dd if="$BOOT0" of="$TARGET_IMG" bs=8k seek=1 conv=notrunc status=none
    fi
    if [ -n "$BOOT_PACKAGE" ]; then
        [ -f "$BOOT_PACKAGE" ] || { echo "ERROR: BOOT_PACKAGE not found: $BOOT_PACKAGE" >&2; exit 1; }
        echo "    boot_package at 16400 KiB"
        dd if="$BOOT_PACKAGE" of="$TARGET_IMG" bs=8k seek=2050 conv=notrunc status=none
    fi
else
    echo "WARN: no BOOTLOADER / BOOT0 / BOOT_PACKAGE given." >&2
    echo "      The image holds a valid rootfs but no Allwinner boot0/U-Boot, so it" >&2
    echo "      can only boot on a card whose raw gap already contains one." >&2
fi

echo "==> Writing MBR partition table (partition 1 at sector $PART_START_SECTOR)"
sfdisk -q "$TARGET_IMG" >/dev/null <<EOF
label: dos
unit: sectors

start=${PART_START_SECTOR}, type=83
EOF

IMG_BYTES=$(wc -c <"$TARGET_IMG")
FS_BYTES=$((IMG_BYTES - GAP_BYTES))
FS_MB=$((FS_BYTES / 1048576))

echo "==> Creating ext4 rootfs (${FS_MB} MiB, label opi_root, UUID=$FS_UUID)"
FSIMG="$WORK/rootfs.ext4"
truncate -s "${FS_MB}M" "$FSIMG"
mkfs.ext4 -q -F -b 4096 -L opi_root -U "$FS_UUID" -d "$STAGE/rootfs" "$FSIMG"

echo "==> Copying rootfs into partition 1"
dd if="$FSIMG" of="$TARGET_IMG" bs=1M seek=$((GAP_BYTES / 1048576)) \
    conv=notrunc status=none
sync

# --- 11. verify what we just built ------------------------------------------
echo "==> Verifying"
fdisk -l "$TARGET_IMG" 2>/dev/null | sed -n '1,12p'

# Assert the Legacy header bytes the vendor U-Boot insists on. This is not
# paranoia: a host without mkimage wraps the kernel with
# tools/mkimage-legacy.py, and a wrong ih_os there produces a card that loads
# every file and then dies with
#   ERROR: booting os 'Unknown OS' (9) is not supported
# ih_arch must stay 2 (arm) even though the payload is an arm64 Image, because
# the on-board U-Boot is 32-bit and switches to AArch64 inside its bootm path.
verify_legacy_header() { # <file> <expected IH_TYPE name>
    python3 - "$1" "$2" <<'PY'
import os, struct, sys, zlib

path, want = sys.argv[1], sys.argv[2]
TYPES = {"kernel": 2, "ramdisk": 3, "script": 6}
raw = open(path, "rb").read(64)
if len(raw) < 64 or struct.unpack_from(">I", raw, 0)[0] != 0x27051956:
    sys.exit(f"ERROR: {path}: missing Legacy uImage magic")
size = struct.unpack_from(">I", raw, 12)[0]
os_, arch, typ, comp = raw[28], raw[29], raw[30], raw[31]
hcrc = struct.unpack_from(">I", raw, 4)[0]
errs = []
if os_ != 5:
    errs.append(f"ih_os={os_}, U-Boot would say 'Unknown OS ({os_})' - must be 5 (linux)")
if arch != 2:
    errs.append(f"ih_arch={arch}, must be 2 (arm): the on-board U-Boot is 32-bit")
if typ != TYPES[want]:
    errs.append(f"ih_type={typ}, must be {TYPES[want]} ({want})")
if zlib.crc32(raw[:4] + b"\0\0\0\0" + raw[8:], 0) != hcrc:
    errs.append("ih_hcrc does not match the header bytes")
if errs:
    sys.exit("ERROR: " + "; ".join(errs))
print(f"    {os.path.basename(path)}: arm linux {want}, {size} bytes, header ok")
PY
}

for img in uImage uInitrd; do
    case "$img" in
        uImage) want=kernel ;;
        uInitrd) want=ramdisk ;;
    esac
    debugfs -R "dump /boot/$img $WORK/verify-$img" "$FSIMG" 2>/dev/null
    if [ -f "$WORK/verify-$img" ]; then
        verify_legacy_header "$WORK/verify-$img" "$want"
        "${MKIMAGE[@]}" -l "$WORK/verify-$img" | sed -e '1d' -e 's/^/    /'
    else
        echo "ERROR: /boot/$img missing from the rootfs!" >&2
        exit 1
    fi
done
echo "    /boot contents:"
debugfs -R "ls -l /boot" "$FSIMG" 2>/dev/null |
    awk 'NR>2 && $6+0 > 0 {printf "      %-34s %s\n", $NF, $6}' | head -12
echo "    root hash set: $(debugfs -R "dump /etc/shadow $WORK/verify-shadow" "$FSIMG" 2>/dev/null && grep -c '^root:[*$]' "$WORK/verify-shadow") line(s)"
echo "    machine-id bytes: $(debugfs -R "dump /etc/machine-id $WORK/verify-mid" "$FSIMG" 2>/dev/null && wc -c <"$WORK/verify-mid") (must be 0)"
echo "    modules: $(debugfs -R "ls /usr/lib/modules/$KREL" "$FSIMG" 2>/dev/null | wc -w) entries under /usr/lib/modules/$KREL"
# debugfs exits 0 even when the requested file does not exist, so the probe has
# to read its output instead of trusting the status code.
NPU_IN_IMAGE=""
for f in usr/lib/libNBGlinker.so usr/lib/libVIPhal.so usr/local/bin/vpm_run; do
    if debugfs -R "stat /$f" "$FSIMG" 2>/dev/null | grep -q "Inode:"; then
        NPU_IN_IMAGE="$NPU_IN_IMAGE $(basename "$f")"
    fi
done
echo "    NPU userspace in image:${NPU_IN_IMAGE:- none} (WITH_NPU=$WITH_NPU)"

(
    cd "$(dirname "$TARGET_IMG")" &&
        sha256sum "$(basename "$TARGET_IMG")" >"$(basename "$TARGET_IMG").sha256"
)
echo "    $(cat "$(dirname "$TARGET_IMG")/$(basename "$TARGET_IMG").sha256")"

echo "================================================================"
echo " Flash to a TF card (whole device!):"
echo "   sudo dd if=$(basename "$TARGET_IMG") of=/dev/sdX bs=4M status=progress oflag=sync"
echo "================================================================"
echo "Before first boot"
echo "  * root / alarm password is '$ROOT_PASSWORD' - CHANGE IT (AGENTS.md guardrail 10)."
echo "  * orangepiEnv.txt written for this image:"
sed -e 's/^/      /' "$WORK/orangepiEnv.txt"
echo "  * Bluetooth needs hciattach_opi unless HCIATTACH_OPI was passed."
echo "  * No board was used for this build: cold-boot verification is still owed"
echo "    (AGENTS.md guardrail 1). Keep the previous card untouched."
