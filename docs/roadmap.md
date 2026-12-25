# Roadmap & Adaptation Tracker — Orange Pi 4 Pro

Last updated: `2026-12-25`

---

## Current Verified Baseline

| Layer | Current Version / Tag | Status |
| :--- | :--- | :--- |
| **Linux Kernel** | `7.4.0-sun60i-net+` (`wzk4work/linux-allwinner-a733` branch `a733-7.4` @ `5bcc91fdd`) | Unattended cold-boot verified, 0 warnings, mainline `pinctrl-sun60i-a733` + mainline `sun6i-dma` |
| **OOT Drivers** | `sunxidrm`, `vipcore`, `sunxi-ve`, 5× `snd_soc_*` (`oot-dma` retired on 7.4+) | Built with GCC 14.2.0 on Debian 13; dual-compatible with 7.3 & 7.4 |
| **Debian OS** | `Debian 13.8 (Trixie)` + `XFCE 4.20` | Verified on TF card (this board variant has no on-board eMMC) |
| **Mesa / GPU Stack** | `Mesa 26.1.6-1~bpo13+1` (`trixie-backports`) | Open-source PowerVR BXM-4-64 Vulkan 1.2 + Zink GL/GLES verified |
| **Arch Linux ARM** | `Arch Linux ARM` (aarch64) on `7.4.0-sun60i-net+` | Booted on hardware (`root=PARTUUID` → `/dev/mmcblk2p1`, systemd `running`, `verify-board.sh` 14 PASS / 2 WARN / 0 FAIL, 0 kernel warnings) via RAM-repaired headers; **flashed artifact has not yet self-booted via `boot.scr`** |

---

## Completed Milestones

### Mainline Linux `7.4` Adaptation & Mainlining Debt Reduction (2026-12-22)
- [x] Parameterized `scripts/build-kernel.sh` and `scripts/install-safe.sh` to derive test artifact names dynamically from `KREL` / `TEST_TAG`, and auto-select mainline `sun6i-dma` on Linux `>= 7.4`.
- [x] Rebased `a733-7.4` cleanly onto upstream `v7.4` (upstream `7.4` natively absorbed `ccu_helper_wait_for_lock` atomic poll and `SUNXI_PINCTRL_NCAT3_REG_LAYOUT`).
- [x] Adapted in-tree `aic8800_fdrv` (`ndo_do_ioctl` removal + `cfg80211_ops.{add,get,del}_key` `enum nl80211_key_type`) and `oot-drm` (`atomic_create_state`, `<drm/drm_fb_helper.h>` & `drm_simple_encoder_init` removal) to Linux `7.4`.
- [x] **Migrated to mainline `pinctrl-sun60i-a733.c` + `pinctrl-sun55i-a523-r.c`**: annotated all 165 DTS pin groups with `allwinner,pinmux`, verified identical IRQ bank mapping (`PB..PK = 0..9`, `PL..PM = 0..1`), deleted 2,851 lines of custom `pinctrl-sun60iw2*.c` (**0 diff vs upstream in `drivers/pinctrl/`**).
- [x] **Migrated to mainline `sun6i-dma.ko`** (`allwinner,sun60i-a733-dma`): verified ES8389 + HDMI audio playback with zero CPU 0 lockups, retiring `oot-dma` on `7.4+` (**0 diff vs upstream in `drivers/dma/`**).
- [x] Promoted `7.4.0-sun60i-net+` as default boot kernel with `7.3.6-sun60i-net+` preserved as fallback; passed unattended cold-boot `scripts/verify-board.sh` with 0 warnings.

### Arch Linux ARM Packaging (`archlinux_support` branch, 2026-12-24/25)
- [x] Added `scripts/build-image-arch.sh`: root-free (user-namespace re-exec) assembly of a flashable Arch Linux ARM `.img` honouring the vendor boot contract (combined blob at sector 16, single MBR partition at sector 65536, `boot.scr → uInitrd/uImage/dtb`, comment-free `orangepiEnv.txt`, `-A arm` 32-bit legacy containers).
- [x] Added `tools/mkimage-legacy.py` + `tools/extract-vendor-payload.sh`: byte-identical `uImage`/`uInitrd` reproduction without host `mkimage`, and extraction of the bootloader blob / `ref_boot.scr` from the vendor `u-boot_partition_fix.sh` payload.
- [x] Vendor-prebuilt path verified end-to-end (kernel `6.18.62-sun60iw2` dumped read-only from the factory Debian image via `debugfs`).
- [x] **Mainline path verified end-to-end on an x86_64 host**: `build-kernel.sh` / `build-oot.sh` cross-compile `7.4.0-sun60i-net+` + 8 OOT `.ko` (`oot-dma` auto-skipped per guardrail 7), and `build-image-arch.sh` emits `out/Orangepi4pro_ArchLinux_aarch64_7.4.0.img` (uImage 22 MiB < 28 MiB, CRC OK).
- [x] Added `overlay/arch/` AIC8800 Bluetooth cold-start attach + `aic8800-bt.service`, `scripts/install-safe-arch.sh` side-by-side install (`mkinitcpio` + `uInitrd`), and distro-aware package checks in `scripts/verify-board.sh` (`pacman -Dk` / `-Qkk`).
- [x] Added project skill `.agents/skills/arch-port/SKILL.md`; PowerVR BVNC firmware bundled from `scripts/fetch-firmware.sh` (Arch `linux-firmware` does not ship it).
- [x] Added `scripts/fetch-npu-userspace.sh`: commit- and SHA256-pinned VIP9000 VIPLite 2.0 runtime (`libNBGlinker.so` + `libVIPhal.so`, variant `glibc-gcc13_2_0`) plus a reproducibly cross-built `vpm_run`; installed into the Arch image **by default** (`WITH_NPU=0` excludes the proprietary blobs for redistribution). Confirmed mainline `etnaviv` is *not* a substitute: it binds `vivante,gc` only, has no `model = 0x9000` hwdb entry and no NN UAPI.
- [x] **Fixed the fatal `ih_os` regression**: `tools/mkimage-legacy.py` wrote `ih_os = 9` (`IH_OS_OPENWRT`) instead of `5` (`IH_OS_LINUX`), which made vendor U-Boot load all three files and then die with `ERROR: booting os 'Unknown OS' (9) is not supported`. Wrapper now reproduces the vendor `uImage`/`uInitrd` byte-for-byte, and both `build-kernel.sh` and `build-image-arch.sh` hard-fail on a bad `ih_arch`/`ih_os`/`ih_type`/`ih_hcrc` instead of shipping one (`tools/inimgscan.py` re-verifies headers inside the finished raw image).
- [x] **Stopped pinning `rootdev=` in `orangepiEnv.txt`.** Mainline enumerates the TF slot as `mmcblk2` (not `mmcblk0`) and ignores the `sunxi-mmcN` aliases, and MBR disk IDs differ per build, so a pinned device path can never be correct. The image now leaves `rootdev` unset so `boot.cmd:52/54` resolves `root=PARTUUID=` from the device U-Boot actually booted; confirmed on hardware (`findmnt` = `/dev/mmcblk2p1`, no initramfs).
- [x] Fixed `aic8800-bt.service`: it was `Type=oneshot` + `RemainAfterExit=yes` while `hciattach_opi -n` never returns, so the job never completed — `multi-user.target` waited forever (`is-system-running` stuck at `starting`) and `Before=bluetooth.service` blocked upper layers. Now `Type=simple` + `Restart=on-failure`; board reaches `running` with `hci0` attached.
- [x] Hardened `verify-board.sh` against optional-tool dependencies: the `lsusb | ... | wc -l || echo 0` idiom produced a two-line value under `set -euo pipefail` on a rootfs without `usbutils` (`[: integer expected`, 6 controllers reported as 0). USB host controllers are now counted from sysfs and the Bluetooth check distinguishes missing BlueZ from a controller that never attached.

---

## Active & Upcoming Milestones

### 1. Kernel 7.4 Stable & Future 7.5 Mainline Maintenance
- [ ] Track `7.4.x` stable point releases (`git rebase` on `a733-7.4` with much smaller delta now that `pinctrl` and `dma` are 100% upstream).
- [ ] Monitor Linux `7.5` / `linux-next` for upstream A733 CCU (`sun60i-a733-ccu`), `sunxi-wdt` (`allwinner,sun60i-a733-wdt`), `i2c-mv64xxx`, and `sun4i-i2s` / `sun50i-h6-dmic` drivers.
- [ ] Publish `v7.4.0` release tarball & refreshed community `.img.xz` when ready.

### 2. Graphics, NPU & Upstream Reduction
- [ ] **PowerVR Window Presentation**: Evaluate Wayland compositors (`labwc` / `weston` / `sway`) or Xorg DRI3/PRIME render offload so windowed Vulkan/Zink apps present via `sunxi-drm` without falling back to `llvmpipe`.
- [ ] **Mainline `etnaviv` VIP9000 Tracking**: Monitor upstream `etnaviv_hwdb.c` and Mesa Teflon for VIP9000 (`model=0x9000`, `productID=0x1000003b`) support.
- [ ] **Upstream PowerVR BVNC**: Track upstreaming `PVR_PACKED_BVNC(36, 56, 104, 183)` in `drivers/gpu/drm/imagination/pvr_device.c` (still not in `v7.4`).

### 3. Debian Continuous Maintenance (`13.x` → `14 Forky`)
- [ ] Track Debian `13.x` point releases and newer `trixie-backports` Mesa builds (check whether `PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1` is eventually dropped for BXM-4-64).
- [ ] Prepare for future Debian `14 (Forky)` upgrade once stable, reusing `.agents/skills/debian-upgrade/SKILL.md`.

### 4. Arch Linux ARM Cold-Boot Acceptance

Artifact awaiting its first self-boot: `out/Orangepi4pro_ArchLinux_aarch64_7.4.0.img`
(3,984,588,800 bytes,
SHA256 `5fd06e330705635be286d59f21802598a1f6c43a0e0bf7bcc8ea192b57e31697`). Both
`uImage` copies inside it are `os=5 arch=2 type=2` and both `uInitrd` copies
`os=5 arch=2 type=3` with valid `ih_hcrc` (re-verified from the raw image, not from
the build log), `orangepiEnv.txt` ships without `rootdev=`, and the image carries
`hciattach_opi`, the AIC8800 firmware, `powervr/rogue_36.56.104.183_v1.fw` and the
VIPLite 2.0 runtime. **This image has now been flashed and the board cold-boots into
Arch Linux** (2026-12-25), so the shipped `boot.scr → uImage + uInitrd + dtb` chain
runs unmodified on real hardware.
- [x] **Mainline `7.4` + Arch Linux ARM booted on the board**: `VFS: Mounted root`, `findmnt` = `/dev/mmcblk2p1`, `EXT4-fs (mmcblk2p1) re-mounted r/w`, `systemctl is-system-running` = `running`, `verify-board.sh` = **14 PASS / 2 WARN / 0 FAIL** with **0** `WARNING`/`BUG`/`Oops`/`Call Trace`. Caveat: that boot used headers repaired in RAM and a hand-written `root=PARTUUID=`; it proved the kernel/DTB/root-resolution/userspace, **not** the artifact's own autoboot.
- [x] **Flashed `out/Orangepi4pro_ArchLinux_aarch64_7.4.0.img` and cold-booted it** into Arch Linux on 2026-12-25, exercising the shipped `boot.scr → uImage + uInitrd + dtb` path with no RAM patching. (The console was in the user's own `minicom` session, so no capture landed on this side; `verify-board.sh` still owes one re-run **on the new card** — the 14 PASS above came from the RAM-repaired boot.)
- [x] **Characterised the `data abort`**: it is a bench artefact of the RAM-patching path, not an image defect. `boot.cmd:61/87` unconditionally loads `uInitrd` and runs `bootm ${kernel_addr_r} ${ramdisk_addr_r} ${fdt_addr_r}`, so if the empty-cpio `comp = 0` stub could trigger the abort the flashed card would not boot — and it does. Gzipping the stub stays a documented fallback, not a needed change.
- [ ] One-shot success rate of `aic8800-bt-attach` / `hciattach_opi` from a true cold start on Arch (attach itself is confirmed working; the unit-type deadlock is fixed).
- [ ] Bluetooth userspace: install `bluez` if `UP RUNNING` is required — the kernel side attaches `hci0` on `ttyS1`, but Arch's minimal base has no BlueZ, so `hci0` stays DOWN and `address` is never exposed.
- [ ] PowerVR user-space on Arch Mesa (Vulkan 1.2 + Zink) and `sunxi-drm` as Xorg `PrimaryGPU`.
- [ ] NPU on Arch: `/dev/vipcore` appears from the `of:N*T*Callwinner,npu` alias with no manual `modprobe` (confirmed present), and `vpm_run` executes a model whose NBG `Target:` is `0x1000003b` (compiling new models still requires Allwinner's ACUITY Toolkit).
- [ ] `install-safe-arch.sh` side-by-side install with a rehearsed `orangepiEnv.txt` switch and rollback.
- [ ] Full `install-safe-arch.sh` rehearsal: side-by-side tagged kernel, manual `orangepiEnv.txt` switch and rollback.
