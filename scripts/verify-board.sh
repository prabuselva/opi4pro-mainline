#!/usr/bin/env bash
set -euo pipefail

# Post-boot full peripheral acceptance verifier for Orange Pi 4 Pro (Allwinner A733).
# Run directly ON the board after booting a new kernel or a Debian/Mesa upgrade.
#
# Hardware checks are distro-neutral; only the package-health check looks at the
# distro (dpkg for Debian/Ubuntu, pacman for Arch Linux ARM).
#
# Optional env vars:
#   RUN_NPU=1      Run /opt/vpm_run sample.txt benchmark if present (default: 1)
#   RUN_VULKAN=1   Run PowerVR vulkaninfo + Zink eglinfo checks if installed (default: 1)

RUN_NPU="${RUN_NPU:-1}"
RUN_VULKAN="${RUN_VULKAN:-1}"

PASS=0
WARN=0
FAIL=0

ok()   { PASS=$((PASS + 1)); printf '[PASS] %-24s %s\n' "$1" "$2"; }
warn() { WARN=$((WARN + 1)); printf '[WARN] %-24s %s\n' "$1" "$2"; }
fail() { FAIL=$((FAIL + 1)); printf '[FAIL] %-24s %s\n' "$1" "$2"; }

echo "================================================================"
echo " Orange Pi 4 Pro Verification — $(date '+%Y-%m-%d %H:%M:%S')"
echo " Kernel: $(uname -a)"
# Distro identity, for the package-manager checks at the end. Sourcing
# /etc/os-release is just variable assignments, and doing it in a subshell keeps
# it from clobbering anything here.
DISTRO="unknown"
DISTRO_NAME=""
if [ -r /etc/os-release ]; then
    DISTRO=$(. /etc/os-release && echo "${ID:-unknown}")
    DISTRO_NAME=$(. /etc/os-release && echo "${PRETTY_NAME:-${ID:-unknown}}")
    echo " Distro: $DISTRO_NAME"
elif [ -f /etc/debian_version ]; then
    DISTRO="debian"
    echo " Debian: $(cat /etc/debian_version)"
fi
echo "================================================================"

# 1. Kernel dmesg health
if DMESG_OUT="$(dmesg 2>/dev/null)"; then
    DMESG_ERRS="$(printf '%s\n' "$DMESG_OUT" | grep -cE 'BUG:|Oops:|Call Trace:|WARNING:' || true)"
else
    DMESG_ERRS="-1"
fi
if [ "$DMESG_ERRS" = "0" ]; then
    ok "dmesg health" "0 WARNING/BUG/Oops/Call Trace"
elif [ "$DMESG_ERRS" = "-1" ]; then
    warn "dmesg health" "unable to read dmesg (run with sudo for full check)"
else
    fail "dmesg health" "${DMESG_ERRS} WARNING/BUG/Oops lines found!"
fi

# 2. CPU cores & big.LITTLE frequencies
CPUS="$(nproc)"
A55_MAX="$(cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq 2>/dev/null || echo 0)"
A76_MAX="$(cat /sys/devices/system/cpu/cpu6/cpufreq/cpuinfo_max_freq 2>/dev/null || echo 0)"
if [ "$CPUS" -eq 8 ] && [ "$A76_MAX" -ge 2000000 ]; then
    ok "CPU / CPUFreq" "${CPUS} cores (A55 max $((A55_MAX/1000)) MHz, A76 max $((A76_MAX/1000)) MHz)"
else
    fail "CPU / CPUFreq" "${CPUS} cores, A55=${A55_MAX}, A76=${A76_MAX}"
fi

# 3. Thermal zones (expect 5)
TZ_COUNT="$(ls -d /sys/class/thermal/thermal_zone* 2>/dev/null | wc -l)"
if [ "$TZ_COUNT" -ge 5 ]; then
    ok "Thermal (THS)" "${TZ_COUNT} thermal zones active"
else
    warn "Thermal (THS)" "only ${TZ_COUNT} thermal zones found (expected 5)"
fi

# 4. uImage size check (< 28 MiB)
KREL="$(uname -r)"
UIMAGE="/boot/uImage-${KREL}"
if [ -f "$UIMAGE" ]; then
    BYTES="$(wc -c < "$UIMAGE")"
    MIB="$((BYTES / 1024 / 1024))"
    if [ "$BYTES" -lt $((28 * 1024 * 1024)) ]; then
        ok "uImage size" "${UIMAGE} = ${MIB} MiB (< 28 MiB)"
    else
        fail "uImage size" "${UIMAGE} = ${MIB} MiB (>= 28 MiB U-Boot limit!)"
    fi
else
    warn "uImage size" "${UIMAGE} not present (side-by-side test boot?)"
fi

# 5. Ethernet (end0)
if [ -d /sys/class/net/end0 ]; then
    CARRIER="$(cat /sys/class/net/end0/operstate 2>/dev/null || echo unknown)"
    ok "Ethernet (end0)" "present (state=${CARRIER})"
else
    fail "Ethernet (end0)" "interface missing"
fi

# 6. Wi-Fi 6 (wlan0)
if [ -d /sys/class/net/wlan0 ]; then
    WSTATE="$(cat /sys/class/net/wlan0/operstate 2>/dev/null || echo unknown)"
    ok "Wi-Fi 6 (wlan0)" "present (state=${WSTATE})"
else
    fail "Wi-Fi 6 (wlan0)" "interface missing"
fi

# 7. Bluetooth 5.4 (hci0)
if command -v hciconfig >/dev/null 2>&1 && hciconfig hci0 2>/dev/null | grep -q "UP RUNNING"; then
    ok "Bluetooth (hci0)" "UP RUNNING"
elif [ -d /sys/class/bluetooth/hci0 ]; then
    # hciattach succeeded, but the kernel only exposes hci0/address once the device
    # is brought UP, which needs a BlueZ userspace (hciconfig/btmgmt). Distinguish a
    # missing userspace from a controller that never attached.
    if command -v hciconfig >/dev/null 2>&1; then
        warn "Bluetooth (hci0)" "present but not UP RUNNING"
    else
        warn "Bluetooth (hci0)" "attached via hciattach; not raised - BlueZ (hciconfig) not installed"
    fi
else
    fail "Bluetooth (hci0)" "hci0 missing"
fi

# 8. Dual DRM (powervr + sunxi-drm)
DRM_DRIVERS="$(for d in /sys/class/drm/card[0-9]/device/driver; do basename "$(readlink -f "$d")" 2>/dev/null; done | tr '\n' ' ')"
if echo "$DRM_DRIVERS" | grep -q "powervr" && echo "$DRM_DRIVERS" | grep -q "sunxi"; then
    ok "DRM (GPU + Display)" "drivers: ${DRM_DRIVERS}"
else
    fail "DRM (GPU + Display)" "missing expected driver (found: ${DRM_DRIVERS:-none})"
fi

# 9. PowerVR Vulkan & Zink (optional if Mesa installed)
if [ "$RUN_VULKAN" = "1" ] && command -v vulkaninfo >/dev/null 2>&1; then
    if PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 vulkaninfo --summary 2>/dev/null | grep -q "PowerVR"; then
        ok "PowerVR Vulkan" "PowerVR BXM-4-64 detected via Mesa"
    else
        warn "PowerVR Vulkan" "vulkaninfo did not report PowerVR"
    fi
    if command -v eglinfo >/dev/null 2>&1 && EGL_PLATFORM=surfaceless MESA_LOADER_DRIVER_OVERRIDE=zink PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 eglinfo -B 2>/dev/null | grep -qi "zink.*PowerVR"; then
        ok "Zink GL/GLES" "hardware renderer over PowerVR Vulkan"
    else
        warn "Zink GL/GLES" "eglinfo missing or Zink did not bind PowerVR"
    fi
fi

# 10. Dual Audio (ES8389 + HDMI) & DMA driver
if [ -f /proc/asound/cards ]; then
    CARDS="$(tr '\n' ' ' < /proc/asound/cards)"
    if echo "$CARDS" | grep -qi "sndi2s" && echo "$CARDS" | grep -qi "hdmi"; then
        ok "Audio (Dual Card)" "ES8389 (sndi2s4) + allwinner-hdmi registered"
    else
        fail "Audio (Dual Card)" "missing card(s): ${CARDS}"
    fi
fi
if lsmod | grep -q '^sun6i_dma'; then
    ok "DMA (A733)" "mainline sun6i_dma loaded"
elif lsmod | grep -q '^sunxi_dma'; then
    ok "DMA (A733)" "OOT sunxi_dma loaded"
else
    fail "DMA (A733)" "neither sun6i_dma nor sunxi_dma loaded!"
fi

# 11. NPU (vipcore) & VPU (cedar_dev)
if [ -c /dev/vipcore ]; then
    if [ "$RUN_NPU" = "1" ] && [ -x /opt/vpm_run/vpm_run ] && [ -f /opt/vpm_run/sample.txt ]; then
        if (cd /opt/vpm_run && ./vpm_run -s sample.txt -l 1 >/dev/null 2>&1); then
            ok "NPU (vipcore)" "/dev/vipcore + vpm_run sample.txt PASS"
        else
            fail "NPU (vipcore)" "/dev/vipcore exists but vpm_run failed"
        fi
    else
        ok "NPU (vipcore)" "/dev/vipcore registered"
    fi
else
    fail "NPU (vipcore)" "/dev/vipcore missing"
fi

if [ -c /dev/cedar_dev ]; then
    ok "VPU (sunxi-ve)" "/dev/cedar_dev registered"
else
    fail "VPU (sunxi-ve)" "/dev/cedar_dev missing"
fi

# 12. USB, PCIe, RTC
# Count host controllers straight from sysfs. The previous `lsusb | awk | wc -l || echo 0`
# was doubly wrong under `set -euo pipefail` on a distro without usbutils: wc emitted
# "0", pipefail turned the missing command (127) into a failed pipeline so `echo 0` also
# fired, and `[` then choked on the resulting two-line value.
USB_BUSES=0
for _hub in /sys/bus/usb/devices/usb*; do
    [ -e "${_hub}" ] && USB_BUSES=$((USB_BUSES + 1))
done
[ "${USB_BUSES}" -ge 4 ] && ok "USB 2/3" "${USB_BUSES} USB host controllers enumerated" || warn "USB 2/3" "only ${USB_BUSES} USB host controllers"

if command -v lspci >/dev/null 2>&1 && lspci 2>/dev/null | grep -qi "1f6d:abcd\|PCI bridge"; then
    ok "PCIe RC" "$(lspci | head -n 1)"
else
    warn "PCIe RC" "bridge not listed or lspci missing"
fi

[ -c /dev/rtc0 ] && ok "RTC (hym8563)" "/dev/rtc0 present" || fail "RTC (hym8563)" "/dev/rtc0 missing"

# 13. Policy routing & nftables
if ip rule show >/dev/null 2>&1 && ip -6 rule show >/dev/null 2>&1; then
    ok "Policy Routing" "ip rule & ip -6 rule supported"
else
    warn "Policy Routing" "ip rule unsupported in current kernel"
fi

# 14. Package manager health (the only distro-specific check)
case "$DISTRO" in
debian | ubuntu)
    if [ -z "$(dpkg --audit 2>/dev/null)" ]; then
        ok "dpkg health" "clean (0 audit issues)"
    else
        fail "dpkg health" "dpkg --audit reported broken packages!"
    fi
    ;;
arch | archarm)
    # pacman -Dk is the real health check: unsatisfied or missing dependencies.
    if DB_OUT="$(pacman -Dk 2>&1)"; then
        ok "pacman db health" "$(printf '%s\n' "$DB_OUT" | tail -n1)"
    else
        fail "pacman db health" "$(printf '%s\n' "$DB_OUT" | head -n3 | tr '\n' ' ')"
    fi
    # -Qkk also flags the /etc edits an assembled image makes on purpose
    # (pacman.conf IgnorePkg, disabled units, shadow), so altered files are a
    # warning to read, not a failure. Needs root: mode 0640 files such as
    # /etc/shadow otherwise report "failed to calculate SHA256 checksum".
    ALTERED=$(pacman -Qkk 2>/dev/null | awk '/altered files$/ { s += $5 } END { print s + 0 }')
    if [ "${ALTERED:-0}" -eq 0 ]; then
        ok "pacman file check" "no altered files"
    else
        warn "pacman file check" "$ALTERED altered file(s) - expected for an image that edits /etc"
    fi
    ;;
*)
    warn "package health" "unknown distro '$DISTRO': skipped dpkg/pacman check"
    ;;
esac
LOG_USE="$(df -P /var/log 2>/dev/null | awk 'NR==2 {gsub("%",""); print $5}')"
if [ -n "$LOG_USE" ] && [ "$LOG_USE" -lt 80 ]; then
    ok "/var/log space" "${LOG_USE}% used"
else
    warn "/var/log space" "${LOG_USE:-?}% used (Debian images cap this at the 47 MiB orangepis-ramlog device)"
fi

echo "================================================================"
echo " Summary: PASS=${PASS}  WARN=${WARN}  FAIL=${FAIL}"
echo "================================================================"
[ "$FAIL" -eq 0 ]
