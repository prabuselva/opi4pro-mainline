---
name: debian-upgrade
description: >-
  Safe in-place Debian point/major upgrade (e.g., Debian 13.x or 13 -> 14 Forky)
  and Mesa backports update runbook for Orange Pi 4 Pro running our custom
  mainline Linux kernel, preserving boot files, OOT drivers, vendor firmware,
  and PowerVR Vulkan/Zink support.
---

# Debian & Mesa Upgrade Skill (Orange Pi 4 Pro)

Use this skill when upgrading Debian point releases, crossing major releases (e.g., `Trixie → Forky`), or updating Mesa / PowerVR userspace graphics packages.

---

## Phase 1: Read-Only Preflight Audit (MANDATORY)

Run on the board before changing any APT sources or packages:
1. Check current OS, kernel, and APT health:
   ```bash
   cat /etc/debian_version && uname -a && dpkg --audit && apt list --upgradable
   ```
2. Check merged-`/usr` status (`ls -ld /bin /lib /sbin`) and disk space:
   - Root filesystem `/` free space (need >= 5 GiB free).
   - **`/var/log` space (`df -h /var/log`)**: CRITICAL! `orangepi-ramlog` mounts `/var/log` on a `47 MiB` `zram1`. Major upgrades write ~16 MiB of `dpkg`/`apt` logs.
3. Verify serial recovery path (`tools/serial/serial_daemon.py`) and `tmux` availability.
4. Probe target APT mirrors (`curl -fsI`) to ensure `main`, `updates`, `security`, `backports`, and `docker-ce` suites return HTTP 200.
5. Check non-dpkg critical files are intact:
   - `/boot/orangepiEnv.txt`, `/boot/uImage-*`, `/boot/uInitrd-*`, `/boot/dtb-*`
   - `/lib/modules/$(uname -r)/extra/*.ko`
   - `/etc/X11/xorg.conf.d/10-sunxi-drm.conf`
   - `/lib/firmware/powervr/rogue_36.56.104.183_v1.fw`
   - `/usr/lib/libNBGlinker.so`, `/usr/lib/libVIPhal.so`

---

## Phase 2: Backup, Free `/var/log`, and Audit Holds

1. Full backup of boot, APT, Xorg, Orange Pi scripts, firmware, and NPU libs:
   ```bash
   BK="/root/backup-$(date +%Y%m%d)"
   sudo mkdir -p "$BK"
   sudo cp -a /boot /etc/apt /etc/X11/xorg.conf.d /usr/lib/orangepi \
     /lib/firmware/powervr /lib/firmware/aic8800d80 /etc/orangepi-release \
     /usr/lib/libNBGlinker.so /usr/lib/libVIPhal.so "$BK/"
   dpkg --get-selections | sudo tee "$BK/dpkg-selections.txt" >/dev/null
   apt-mark showmanual | sudo tee "$BK/apt-manual.txt" >/dev/null
   ```
2. Free `/var/log` (`zram1`) to >= 30 MiB free:
   ```bash
   sudo rm -f /var/log/sysstat/sa[0-9]* /var/log/sysstat/sar[0-9]*
   sudo journalctl --vacuum-size=2M
   df -h /var/log
   ```
3. Verify vendor package holds (`apt-mark showhold`):
   - **Keep held**: `orangepi-bsp-cli-orangepi4pro`, `orangepi-bsp-desktop-orangepi4pro`, `orangepi-firmware`, `orangepi-plymouth-theme`, `linux-u-boot-orangepi4pro-current`, and any retained fallback `linux-{image,dtb,headers}-current-sun60iw2*` packages (plus `wiringpi`).
   - **Do NOT hold**: `orangepi-config` or `orangepi-*-desktop-xfce` (their obsolete dependencies can block APT resolution across major releases).

---

## Phase 3: Dry-Run Simulation

1. Switch APT sources to the target release suite, run `sudo apt-get update`, and inspect:
   ```bash
   apt-get full-upgrade -s
   ```
2. Audit EVERY package in the `REMOVED` list:
   - Confirm zero vendor firmware/BSP packages, zero SSH/NetworkManager/BlueZ/LightDM/XFCE core packages are removed.
   - Confirm zero dependency conflicts or unexpectedly held-back packages.
3. Ask user for confirmation before executing a major release upgrade.

---

## Phase 4: Execute Inside `tmux` (Pre-download + Two-Stage)

Always run inside a board `tmux` session (protects against SSH/Wi-Fi drop during `openssh-server` or `NetworkManager` restart):
```bash
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none
export NEEDRESTART_MODE=a
DPKG_OPTS="-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"

sudo -E apt-get -y -d full-upgrade
sudo -E apt-get $DPKG_OPTS -y upgrade --without-new-pkgs
sudo -E apt-get $DPKG_OPTS -y full-upgrade
sudo dpkg --audit
```
Monitor `df -h /var/log` during long upgrades so `zram1` never reaches 100%.

---

## Phase 5: Pre-Reboot Integrity Verification (MANDATORY)

Before running `sudo reboot`, verify against `$BK`:
1. `/boot/orangepiEnv.txt`, `uImage-*`, `uInitrd-*`, and `dtb-*` match backup byte-for-byte (or any regenerated `uInitrd-*` is verified `ARM Linux RAMDisk Image` via `mkimage -l`).
2. `/usr/lib/orangepi/orangepi-hardware-optimization` still contains the Bluetooth `rfkill` unblock + `lpm=0` + `btwrite 0→1` pulse + `hciattach_opi ... 1500000 flow` fix.
3. `/etc/X11/xorg.conf.d/10-sunxi-drm.conf`, PowerVR firmware, AIC8800 firmware, and NPU `.so` libraries are intact.
4. `sudo sshd -t` passes; `ssh`, `NetworkManager`, `bluetooth`, `lightdm`, `orangepi-hardware-optimize`, `orangepi-ramlog`, `orangepi-zram-config` are `enabled`.

---

## Phase 6: Post-Reboot & Mesa PowerVR Verification

1. Reboot and run `./scripts/verify-board.sh`.
2. For Mesa / PowerVR updates (e.g., from backports):
   ```bash
   sudo apt-get install -t <suite>-backports -y mesa-vulkan-drivers vulkan-tools
   PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 vulkaninfo --summary
   MESA_LOADER_DRIVER_OVERRIDE=zink PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 eglinfo -B
   ```
   Verify `PowerVR B-Series BXM-4-64 MC1` (`deviceID = 0x36104183`), GPU IRQ increments, and `dmesg` remains 0 errors / 0 warnings.
3. Update `docs/roadmap.md` and upgrade docs.
