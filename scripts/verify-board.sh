#!/usr/bin/env bash
set -euo pipefail

# Post-boot full peripheral acceptance verifier for Orange Pi 4 Pro (Allwinner A733).
# Run directly ON the board after booting a new kernel or Debian/Mesa upgrade.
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
[ -f /etc/debian_version ] && echo " Debian: $(cat /etc/debian_version)"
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
    warn "Bluetooth (hci0)" "present but not UP RUNNING"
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
USB_BUSES="$(lsusb 2>/dev/null | awk '{print $2}' | sort -u | wc -l || echo 0)"
[ "$USB_BUSES" -ge 4 ] && ok "USB 2/3" "${USB_BUSES} USB buses enumerated" || warn "USB 2/3" "only ${USB_BUSES} USB buses"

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

# 14. APT / dpkg health & /var/log zram1 space
if [ -z "$(dpkg --audit 2>/dev/null)" ]; then
    ok "dpkg health" "clean (0 audit issues)"
else
    fail "dpkg health" "dpkg --audit reported broken packages!"
fi
LOG_USE="$(df -P /var/log 2>/dev/null | awk 'NR==2 {gsub("%",""); print $5}')"
if [ -n "$LOG_USE" ] && [ "$LOG_USE" -lt 80 ]; then
    ok "/var/log space" "${LOG_USE}% used"
else
    warn "/var/log space" "${LOG_USE:-?}% used (orangepi-ramlog 47 MiB limit)"
fi

echo "================================================================"
echo " Summary: PASS=${PASS}  WARN=${WARN}  FAIL=${FAIL}"
echo "================================================================"
[ "$FAIL" -eq 0 ]
