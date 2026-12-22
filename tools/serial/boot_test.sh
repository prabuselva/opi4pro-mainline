#!/usr/bin/env bash
set -euo pipefail

# Generalized U-Boot side-by-side test boot script for Orange Pi 4 Pro (Allwinner A733).
# Requires tools/serial/serial_daemon.py to be running.
#
# Reads machine-local defaults from .env.local (if present) and allows env overrides:
#   UIMAGE_PATH    Path on mmc 2:1 (default: /boot/uImage-7.3.6-a733-test)
#   DTB_PATH       Path on mmc 2:1 (default: /boot/dtb-7.3.6-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb)
#   INITRD_PATH    Optional uInitrd path on mmc 2:1 (default: empty = direct root mount)
#   MMC_DEV        U-Boot MMC device index (default: 2 for eMMC; 0 for TF card)
#   ROOT_PARTUUID  Root partition PARTUUID (required; set in .env.local or env)
#   ARM_WDT        1 = arm 16s hardware watchdog before bootm (default: 1)
#   TRIGGER_REBOOT 1 = SSH reboot board first (default: 1); 0 = wait for manual power-cycle
#   EXTRA_ARGS     Extra kernel bootargs (or pass as $1)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

if [ -f "$REPO_ROOT/.env.local" ]; then
    # shellcheck disable=SC1091
    source "$REPO_ROOT/.env.local"
fi

SERCMD="python3 $SCRIPT_DIR/sercmd.py"
FIFO="${SERIAL_FIFO:-/tmp/opi-serial.fifo}"
BOARD_SSH_USER="${BOARD_SSH_USER:-orangepi}"
BOARD_IPS="${BOARD_IPS:-}"
MMC_DEV="${MMC_DEV:-2}"
UIMAGE_PATH="${UIMAGE_PATH:-/boot/uImage-7.3.6-a733-test}"
DTB_PATH="${DTB_PATH:-/boot/dtb-7.3.6-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb}"
INITRD_PATH="${INITRD_PATH:-}"
ARM_WDT="${ARM_WDT:-1}"
TRIGGER_REBOOT="${TRIGGER_REBOOT:-1}"
EXTRA_ARGS="${1:-${EXTRA_ARGS:-}}"

if [ -z "${ROOT_PARTUUID:-}" ] || [ "$ROOT_PARTUUID" = "YOUR-ROOT-PARTUUID" ]; then
    echo "ERROR: ROOT_PARTUUID is not set. Configure .env.local or pass ROOT_PARTUUID=..." >&2
    exit 1
fi

if [ ! -p "$FIFO" ]; then
    echo "ERROR: Serial FIFO $FIFO not found. Start serial_daemon.py first." >&2
    exit 1
fi

run_ser() {
    local out
    out=$($SERCMD "$@")
    printf '%s\n' "$out"
    if printf '%s\n' "$out" | grep -q '\[sercmd: timeout\]'; then
        echo "ERROR: sercmd timed out!" >&2
        return 1
    fi
}

echo "=== 1. Arming U-Boot autobreak ==="
echo "@autobreak on" > "$FIFO"

if [ "$TRIGGER_REBOOT" = "1" ] && [ -n "$BOARD_IPS" ]; then
    for ip in $BOARD_IPS; do
        if ssh -o ConnectTimeout=2 -o BatchMode=yes "${BOARD_SSH_USER}@${ip}" 'sudo sync && sudo reboot' 2>/dev/null; then
            echo "Triggered reboot via ${ip}"
            break
        fi
    done
else
    echo "Waiting for board reset/power-cycle..."
fi

echo "=== 2. Waiting for U-Boot prompt (autobreak) ==="
run_ser --wait "daemon: autoboot interrupted" --timeout 150
sleep 0.5
echo "@autobreak off" > "$FIFO"
sleep 0.5

echo "=== 3. Loading uImage + DTB from mmc ${MMC_DEV}:1 ==="
run_ser --wait "=>" --timeout 15 -- "mmc dev ${MMC_DEV}; part list mmc ${MMC_DEV}"
run_ser --wait "=>" --timeout 25 -- "load mmc ${MMC_DEV}:1 0x41000000 ${UIMAGE_PATH}"
run_ser --wait "=>" --timeout 15 -- "load mmc ${MMC_DEV}:1 0x43000000 ${DTB_PATH}"
run_ser --wait "=>" --timeout 10 -- "fdt addr 0x43000000; fdt resize 65536"

BOOTM_INITRD="-"
if [ -n "$INITRD_PATH" ]; then
    run_ser --wait "=>" --timeout 25 -- "load mmc ${MMC_DEV}:1 0x46000000 ${INITRD_PATH}"
    BOOTM_INITRD="0x46000000"
fi

BOOTARGS="console=ttyS0,115200 earlycon=uart,mmio32,0x02500000 root=PARTUUID=${ROOT_PARTUUID} rootfstype=ext4 rootwait rw panic=5 oops=panic softlockup_panic=1 hung_task_panic=1 hung_task_timeout_secs=30 sysrq_always_enabled=1 ${EXTRA_ARGS}"
run_ser --wait "=>" --timeout 10 -- "setenv bootargs '${BOOTARGS}'"

if [ "$ARM_WDT" = "1" ]; then
    echo "=== 4. Arming hardware watchdog (16s) & booting ==="
    run_ser --wait "orangepi4pro login:" --timeout 75 -- "mw.l 0x02050010 0x16aa0001; mw.l 0x02050014 0x16aa00b1; bootm 0x41000000 ${BOOTM_INITRD} 0x43000000"
else
    echo "=== 4. Booting without U-Boot WDT arm ==="
    run_ser --wait "orangepi4pro login:" --timeout 75 -- "bootm 0x41000000 ${BOOTM_INITRD} 0x43000000"
fi

echo "=== 5. Boot reached login! Checking SSH ==="
sleep 4
for ip in $BOARD_IPS; do
    if ssh -o ConnectTimeout=2 -o BatchMode=yes "${BOARD_SSH_USER}@${ip}" 'uname -a; uptime' 2>/dev/null; then
        echo "SSH reachable at ${ip}"
        exit 0
    fi
done
echo "WARN: Login reached on serial, but SSH not yet reachable on configured BOARD_IPS."
