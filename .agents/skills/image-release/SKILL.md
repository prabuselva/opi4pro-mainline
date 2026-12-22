---
name: image-release
description: >-
  Build, sanitize, TF-card verify, and package official-spec flashable .img.xz
  community images and side-by-side kernel release tarballs for Orange Pi 4 Pro.
---

# Community Image & Release Packaging Skill (Orange Pi 4 Pro)

Use this skill when packaging either:
1. A **side-by-side kernel bundle** (`orangepi4pro-linux-<KREL>-rN.tar.gz`) for existing installations, or
2. A **full flashable community image** (`Orangepi4pro_Debian<VER>_<SUITE>_XFCE_Linux<KVER>_Mesa<MVER>.img.xz`) for TF card / eMMC flashing.

---

## 1. Side-by-Side Kernel Tarball Specification

Include only clean, versioned files that NEVER overwrite `/boot/orangepiEnv.txt`:
- `/boot/uImage-<KVER>-a733-test` (`< 28 MiB`, `mkimage -A arm`)
- `/boot/uInitrd-<KVER>-a733-test` (`mkimage -A arm -T ramdisk`)
- `/boot/dtb-<KVER>-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb`
- `/boot/config-<KREL>`
- `/lib/modules/<KREL>/` (with `sun6i-dma.ko` removed, all 9 OOT `.ko` in `extra/`, fresh `depmod -a`)
- `/etc/X11/xorg.conf.d/10-sunxi-drm.conf`
- Do **NOT** bundle Imagination PowerVR proprietary firmware binary directly in git/release archives (users fetch and SHA256-verify it with `scripts/fetch-firmware.sh`, or verify license rules if included in full OS image).

---

## 2. Full Flashable `.img.xz` Specification

Build inside an isolated staging directory on the board (e.g., `/var/tmp/opi4pro-image-build`) with **zero modification to host eMMC**:

### Disk & Bootloader Layout (Must Match Official `platform_install.sh`)
- Partition table: `dos` (MBR)
- Reserved boot area: first `32 MiB` (sectors `0..65535`)
  - `boot0_sdcard.fex` written at `8 KiB`: `dd if=boot0_sdcard.fex of=$IMG bs=8k seek=1 conv=notrunc`
  - `boot_package.fex` written at `16400 KiB`: `dd if=boot_package.fex of=$IMG bs=8k seek=2050 conv=notrunc`
- Partition 1: starts at sector `65536`, `ext4`, label `opi_root`, freshly generated `UUID` synced into both `/boot/orangepiEnv.txt` (`rootdev=UUID=...`) and `/etc/fstab`.
- Target uncompressed image size: `<= 6 GiB` (fits any 8 GB+ TF card); compress with `xz -T4 -9` (target `< 2 GiB` GitHub Release single-file limit; previous release was ~992 MiB).

### Mandatory Content & Privacy Sanitization Checklist
Before unmounting the staging rootfs, verify ALL items:
- [ ] Only the target mainline kernel + DTB + modules remain (remove old `6.6.98` vendor kernel/headers packages and orphaned old-release libraries).
- [ ] `/boot/orangepiEnv.txt` points to target `kernel_release` and new partition `UUID`.
- [ ] `/usr/lib/orangepi/orangepi-hardware-optimization` has the cold-boot Bluetooth `rfkill` + `lpm=0` + `btwrite 0→1` + `flow` fix.
- [ ] APT sources switched to global mirrors (`deb.debian.org`) rather than region-locked mirrors.
- [ ] Rebuilt clean `/home/orangepi` and `/root` from `/etc/skel`.
- [ ] Removed ALL personal artifacts:
  - `/etc/NetworkManager/system-connections/*` (Wi-Fi SSIDs/passwords)
  - Personal proxies (`mihomo`/`sing-box` configs, subscriptions, systemd overrides)
  - SSH user keys (`~/.ssh/*`), host keys (`/etc/ssh/ssh_host_*`), personal accounts/shares, crontabs, bash/zsh histories, `/var/log/*`, `/etc/machine-id` (truncate to empty)
- [ ] Passwords reset to official Orange Pi defaults (`orangepi` / `orangepi`, `root` / `orangepi`).
- [ ] First-boot services enabled: `orangepi-resize-filesystem` (auto-expand rootfs on first boot) and `orangepi-firstrun` (regenerate SSH host keys).

---

## 3. Mandatory TF Card Cold-Boot Acceptance

Never publish an `.img.xz` without flashing it to a real TF card and verifying an offline cold boot:
1. Verify rootfs auto-expands to full TF card capacity (`df -h /`).
2. Verify new `/etc/machine-id` and SSH host keys are generated; default `orangepi` login works.
3. Run `./scripts/verify-board.sh` on the TF-booted system — confirm offline Bluetooth `hci0 UP RUNNING` + BLE scan, Wi-Fi scan, Ethernet, HDMI/XFCE, dual audio, Mesa PowerVR Vulkan/Zink, NPU `vpm_run`, VPU, USB 2/3, PCIe, RTC, and 0 kernel warnings.

---

## 4. Checksums & GitHub Release Publishing

1. Generate `SHA256SUMS` for all release artifacts.
2. Only publish via `gh release create` after explicit user approval, with bilingual (EN + ZH) release notes covering kernel commit, defconfig highlights, Mesa/Debian versions, SHA-256, and installation instructions.
