---
name: kernel-upgrade
description: >-
  End-to-end runbook for upgrading Orange Pi 4 Pro (Allwinner A733 / sun60iw2)
  to a newer stable or mainline Linux kernel (e.g., 7.3.8, 7.4, 7.5), including
  git rebase of linux-allwinner-a733, OOT driver API porting, uImage size verification,
  serial side-by-side WDT test boot, full peripheral verification, and default kernel promotion.
---

# Kernel Upgrade Skill (Orange Pi 4 Pro / Allwinner A733)

Use this skill whenever adapting Orange Pi 4 Pro to a new stable point release (e.g., `7.3.6 → 7.3.8`) or a new mainline release (e.g., `7.3 → 7.4` / `7.4-rcN`).

---

## Phase 1: Assess Upstream Delta

1. Run `./scripts/check-upstream.sh` to check current `kernel.org` mainline/stable/linux-next versions against the local baseline.
2. Fetch the target release changelog or git log:
   - Check if upstream `linux` merged any `sun60iw2` / `allwinner` / `sunxi` / `imagination` (PowerVR BVNC `36.56.104.183`) / `etnaviv` (VIP9000 `0x9000` / `0x1000003b`) patches that allow dropping in-tree patches or OOT workarounds.
   - Check for kernel API changes affecting in-tree `aic8800` or the 6 OOT driver trees (`oot/oot-{dma,drm,inc,sound,ve,vipcore}`).

---

## Phase 2: Rebase Kernel Tree (`wzk4work/linux-allwinner-a733`)

1. Fetch upstream tag (from `gregkh/linux` or `torvalds/linux`):
   ```bash
   git fetch upstream tag v<TARGET>
   ```
2. Branch strategy:
   - **Same minor series** (e.g., `7.3.6 → 7.3.8`): rebase or create a clean branch off `a733-7.3` onto `v7.3.8`.
   - **New minor/major series** (e.g., `7.3 → 7.4`):
     ```bash
     git checkout -b a733-7.4 a733-7.3
     git rebase v7.4
     ```
3. Verify critical in-tree fixes survived the rebase:
   - `ccu_helper_wait_for_lock()` uses `readl_relaxed_poll_timeout_atomic()` (never sleeping poll).
   - `drivers/gpu/drm/imagination/{pvr_device.c,pvr_drv.c}` includes `PVR_PACKED_BVNC(36, 56, 104, 183)`.
   - `sun60i-a733-orangepi-4-pro.dts` preserves:
     - `uart1..uart8` `reg-shift = <2>; reg-io-width = <4>;`
     - `reg_bldo5` & `reg_cldo1` locked at `1800000 uV`
     - `&sdc1` `vmmc-supply = <&reg_sdc0_vcc>`, `vqmmc-supply = <&reg_cldo1>`
     - `&sdc0` `cd-gpios = <&pio PF 6 (GPIO_ACTIVE_HIGH | GPIO_PULL_UP)>`, `cd-debounce-delay-ms = <200>`, `max-frequency = <50000000>`
     - `reg_pb8_en` (`regulator-fixed`, NEVER `gpio-hog` under `&pio`)
     - `&pio` `vcc-pk-supply = <&reg_bldo1>`

---

## Phase 3: Configure & Build Kernel + OOT Modules

1. Sync `configs/orangepi4pro_defconfig`:
   - Keep `CONFIG_LOCALVERSION="-sun60i-net"` (or chosen fixed suffix) and `# CONFIG_LOCALVERSION_AUTO is not set`.
   - Preserve policy routing (`CONFIG_IP_ADVANCED_ROUTER=y`, `CONFIG_IP_MULTIPLE_TABLES=y`, `CONFIG_IPV6_MULTIPLE_TABLES=y`, `CONFIG_TUN=y`) and `nf_tables`/NAT/TPROXY modules.
   - Run `make ARCH=arm64 olddefconfig` and review new Kconfig prompts.
2. Build kernel (`Image`, `sun60i-a733-orangepi-4-pro.dtb`, in-tree modules) and pack **32-bit Legacy `uImage`** (`mkimage -A arm -a 0x41000000 -e 0x41000000`):
   - **Hard check**: `uImage` MUST be **strictly `< 28 MiB`** (target `22–24 MiB`).
3. Build OOT modules strictly in dependency order via `scripts/build-oot.sh`:
   1. `oot-dma` (`sunxi-dma.ko`)
   2. `oot-drm` (`sunxidrm.ko`) — MUST finish before `oot-sound`
   3. `oot-sound` (`KBUILD_EXTRA_SYMBOLS=.../oot-drm/Module.symvers`, `-DCONFIG_AW_DRM_HDMI20=1`)
   4. `oot-vipcore` (`vipcore.ko`) — verify `down_write` on `mmap_lock` for all user mapping paths
   5. `oot-ve` (`sunxi-ve.ko`) — verify `regulator_get_optional(..., "ve")`
4. If any OOT module fails to compile against the new kernel API, adapt minimally in `oot/` (or `oot/oot-inc/` shims) and record the new API delta in `docs/porting-guide.md`.

---

## Phase 4: Safe Side-by-Side Install & Serial WDT Test Boot

1. Install modules and side-by-side boot artifacts (`-test` suffix) **without touching `/boot/orangepiEnv.txt`**:
   - Delete `/lib/modules/<KREL>/kernel/drivers/dma/sun6i-dma.ko` before `depmod -a <KREL>`.
   - Generate `uInitrd` with `mkimage -A arm -O linux -T ramdisk -C none`.
   - Ensure `/etc/X11/xorg.conf.d/10-sunxi-drm.conf` and `/lib/firmware/powervr/rogue_36.56.104.183_v1.fw` are in place.
2. Ensure `tools/serial/serial_daemon.py` is running on the host and run:
   ```bash
   UIMAGE_PATH=/boot/uImage-<TARGET>-a733-test \
   DTB_PATH=/boot/dtb-<TARGET>-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb \
   ARM_WDT=1 \
   ./tools/serial/boot_test.sh
   ```
3. Once booted, run `./scripts/verify-board.sh` on the board and verify:
   - `uname -r` matches target `<KREL>`.
   - **Zero** `WARNING` / `BUG` / `Oops` / `Call Trace` in `dmesg` (both at boot and after running `vpm_run` + `vulkaninfo` + `eglinfo` + `speaker-test`).
   - All peripherals pass: 8 CPUs + 2.002 GHz, 5 thermal zones, `end0`, `wlan0`, `hci0 UP RUNNING`, `powervr` + `sunxi-drm` + LightDM/XFCE, ES8389 (`0x10`) + HDMI audio, `vipcore`, `cedar_dev`, USB 2/3, PCIe RC, RTC, `ip rule` / `nft`, TF card (if inserted).

---

## Phase 5: Promote Default Boot & Sync Docs

Only after Phase 4 passes 100% AND user confirms:
1. Back up current `/boot/orangepiEnv.txt` to `/boot/orangepiEnv.txt.bak-<old>`.
2. Copy verified `-test` `uImage`, `uInitrd`, and `dtb` into `/boot/*-<KREL>` and update `kernel_release=<KREL>` in `/boot/orangepiEnv.txt`.
3. Perform an **unattended cold reboot** (`sudo reboot`) and re-run `./scripts/verify-board.sh` to confirm automatic boot (including Bluetooth cold-boot `hci0 UP RUNNING`).
4. Update `configs/orangepi4pro_defconfig`, `docs/roadmap.md`, `README.md`, `README_zh.md`, and (if requested) the user's Obsidian docs. Do NOT `git push` until asked.
