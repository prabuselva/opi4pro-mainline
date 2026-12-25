---
name: arch-port
description: >-
  Arch Linux ARM adaptation for Orange Pi 4 Pro: assemble a flashable .img on the
  build host (no board, no loop mount) from the ArchLinuxARM-aarch64 rootfs plus
  vendor or mainline kernel artifacts, maintain the side-by-side Arch installer,
  and track what still owes hardware acceptance.
---

# Arch Linux ARM Port Skill (Orange Pi 4 Pro)

Use this skill when building or refreshing the Arch Linux ARM image, touching the
boot contract shared with Debian, or maintaining `scripts/install-safe-arch.sh` /
`overlay/arch/`. The Debian red lines in `AGENTS.md` still apply unchanged; this
skill only adds the Arch delta. Background and rationale:
[`docs/archlinux-port-guide.md`](../../../docs/archlinux-port-guide.md).

---

## 1. Files owned by the Arch layer

| Path | Role |
| :--- | :--- |
| `scripts/build-image-arch.sh` | Board-less assembly of the flashable `.img` (MBR + blob + ext4 via `mkfs.ext4 -d`) |
| `scripts/install-safe-arch.sh` | On-board side-by-side kernel install (`mkinitcpio` preset + `uInitrd`, never touches `orangepiEnv.txt`) |
| `overlay/arch/` | AIC8800 Bluetooth cold-boot attach script + `aic8800-bt.service` |
| `scripts/fetch-npu-userspace.sh` | Commit- and SHA256-pinned VIP9000 userspace (`libNBGlinker.so`, `libVIPhal.so`) + cross-built `vpm_run`; called by the image build by default |
| `boot/vendor/` | Vendor `boot.cmd` / `boot.scr` and their provenance notes |
| `tools/mkimage-legacy.py` | Legacy `uImage`/`uInitrd` wrapper for hosts without `mkimage` |
| `tools/extract-vendor-payload.sh` | Pulls the bootloader blob + `ref_boot.scr` out of Allwinner's `u-boot_partition_fix.sh` |
| `scripts/verify-board.sh` | Shared verifier; only check 14 (package health) branches on distro |

**Do not** add distro conditionals to `scripts/build-kernel.sh` or
`scripts/build-oot.sh`. The build layer stays distribution-neutral; Debian
assumptions live in the install/verify layer, and Arch gets its own files.

---

## 2. Boot contract (hard requirements from the vendor U-Boot)

- Raw gap `0..32 MiB` holds one combined boot0 + TF-A + SCP + U-Boot blob
  (`18178048` bytes) written at **sector 16**: `dd bs=512 seek=16`.
- Partition table `dos`, **single partition starting at sector 65536**, id `83`.
- `/boot/boot.scr` loads, in this order: `uInitrd` → `uImage` → `dtb/${fdtfile}`,
  then `bootm kernel ramdisk fdt`. Never hand-edit `boot.scr`.
- `uImage` and `uInitrd` containers must be **32-bit `-A arm`** even though the
  kernel is aarch64 (`AGENTS.md` guardrail 1). `boot.scr` is a different animal:
  `-A arm64 -T script`. `uImage` stays `< 28 MiB` (guardrail 2).
- The Legacy header bytes are as load-bearing as the `-A` flag: **`ih_os` must be
  `5` (`IH_OS_LINUX`) and `ih_arch` must be `2` (`IH_ARCH_ARM`)**. On a host
  without `mkimage` the build falls back to `tools/mkimage-legacy.py`, and a wrong
  enum there produces a card that loads every file, prints
  `Image Type: ARM Unknown OS Kernel Image`, then dies with
  `ERROR: booting os 'Unknown OS' (9) is not supported`. Both build scripts now
  assert the header (`ih_os`/`ih_arch`/`ih_type` + `ih_hcrc`) after wrapping, so
  the failure surfaces on the build host instead of the board.
- `/boot/orangepiEnv.txt` is read with `env import -t`: **no comment lines**, only
  the vendor keys (`verbosity bootlogo console earlycon overlay_prefix fdtfile
  rootdev rootfstype extraargs overlays user_overlays docker_optimizations`).
- Env file lookup order is `bananapiEnv.txt → radxaEnv.txt → orangepiEnv.txt →
  a733-allwinnerEnv.txt`; never create one of the first two names in `/boot`.
- `root=` may only be `/dev/...` or `PARTUUID=`. Without a real initramfs the
  kernel does not understand `root=UUID=` (it resolves `PARTUUID=` itself in
  `block/early-lookup.c`, so that form is safe).
- **Do not pin `rootdev` in `orangepiEnv.txt`.** `boot.cmd` line 52 runs
  `part uuid ${devtype} ${devnum}:1 partuuid` unconditionally and line 54 then
  falls back to `root=PARTUUID=${partuuid}` whenever `rootdev` is unset — i.e. the
  device U-Boot actually booted from. The vendor BSP's `/dev/mmcblk0p1` is *not*
  mainline numbering: measured on `7.4.0-sun60i-net+`, the TF slot is **`mmcblk2`**
  (`4020000.sdmmc`, the host with the CD GPIO), the AIC8800 SDIO module is `mmc1`
  and the eMMC host is `mmc0`. Hard-coding `mmcblk0p1` hangs the boot at
  `Waiting for root device /dev/mmcblk0p1...`. `/etc/fstab` still mounts `/` by FS UUID.

---

## 3. Inputs and where they legitimately come from

| Input | Source |
| :--- | :--- |
| Arch rootfs | `ArchLinuxARM-aarch64-latest.tar.gz`. Upstream TLS cert does not cover the `os.` host, so prefer a TLS mirror (TUNA). **Always pass `ARCH_ROOTFS_SHA256`** — omitting it means no verification. |
| Bootloader blob + `ref_boot.scr` | `VENDOR_FIX_SCRIPT=<BSP>/scripts/u-boot_partition_fix.sh` (embedded base64 + tar.gz payload). ⚠️ That script is **not** in the Debian image's `/usr/sbin`; it lives in the Allwinner BSP repo or on a running board. |
| `hciattach_opi` + AIC8800 firmware | Read-only from the vendor Debian rootfs: `debugfs -R "dump /usr/bin/hciattach_opi" <part.img>`, `debugfs -R "rdump /usr/lib/firmware/aic8800" <part.img>`. No root needed on a file image. |
| Vendor kernel artifacts | Same way: `uImage`, `initrd.img-<KREL>`, `config-*`, DTB, whole `modules/<KREL>`. |
| PowerVR firmware | `scripts/fetch-firmware.sh` (upstream licence — never committed). Put `powervr/rogue_36.56.104.183_v1.fw` in `FW_DIR` alongside the AIC8800 blobs so the image ships it: Arch `linux-firmware` does **not** carry this BVNC. |
| VIP9000 userspace | `scripts/fetch-npu-userspace.sh` — pinned `ZIFENG278/ai-sdk@fc90006d0f6569da2f6726c2d8395877686f5aca`, per-file SHA256, variant `glibc-gcc13_2_0/v2.0`. Proprietary, mirror repo has **no licence**: `WITH_NPU=0` before publishing an image. |

Upstream BlueZ `hciattach` has **no `aic` protocol**, so there is no graceful
fallback: without `hciattach_opi` Bluetooth stays off and the overlay says so.

---

## 4. Build

Host needs only `tar`, `e2fsprogs` (`mkfs.ext4`/`debugfs`), `util-linux`
(`sfdisk`/`fdisk`), `cpio`, `openssl`, `curl`, `python3`. No `mkimage` → the
script automatically uses `tools/mkimage-legacy.py`. As non-root it re-execs
into a user namespace, requesting the caller's `/etc/subuid`/`/etc/subgid` range
(`unshare -r` alone maps only uid 0 and cannot restore `alarm` = uid 1000).

**Vendor-prebuilt mode** (lowest host requirements, validated):

```bash
A=~/projects/opi4-pro/artifacts
PREBUILT_DIR=$A/vendor-kernel \
VENDOR_FIX_SCRIPT=../Allwinner-A733-kernel/scripts/u-boot_partition_fix.sh \
ARCH_ROOTFS=$A/alarm-aarch64.tar.gz \
ARCH_ROOTFS_SHA256=<sha256> \
FW_DIR=$A/vendor-firmware \
HCIATTACH_OPI=$A/vendor-kernel/hciattach_opi \
IMG_SIZE=3800M \
    scripts/build-image-arch.sh
```

**Mainline mode** — cross-compiling on an x86_64 host (validated) needs
`aarch64-linux-gnu-gcc` + `bc`; without `mkimage` both scripts fall back to
`tools/mkimage-legacy.py` (a shim on `PATH` works too). The `oot/` driver sources
live in this repo — no token is required.

```bash
KERNEL_SRC=../linux-allwinner-a733 CROSS_COMPILE=aarch64-linux-gnu- ./scripts/build-kernel.sh
KERNEL_SRC=../linux-allwinner-a733 CROSS_COMPILE=aarch64-linux-gnu- ./scripts/build-oot.sh
```

then the same command as above with `PREBUILT_DIR` dropped — **pass every input
explicitly**; validated on an x86_64 host:

```bash
A=~/projects/opi4-pro/artifacts
CROSS_COMPILE=aarch64-linux-gnu- \
VENDOR_FIX_SCRIPT=../Allwinner-A733-kernel/scripts/u-boot_partition_fix.sh \
ARCH_ROOTFS=$A/alarm-aarch64.tar.gz \
ARCH_ROOTFS_SHA256=42a4eeaa038994ffd31fa173256ef2f0ef511358eeb41b9ea1f8626391b9b319 \
FW_DIR=$A/firmware-arch \
HCIATTACH_OPI=$A/vendor-kernel/hciattach_opi \
TEST_TAG=7.4.0-a733-test \
    scripts/build-image-arch.sh
```

`FW_DIR` must point at a tree that contains **`powervr/`**. `$A/firmware-arch`
(AIC8800 + `rogue_36.56.104.183_v1.fw`) does; `$A/vendor-firmware` has the AIC
rails but **no** `powervr/`, so the GPU never probes and `powervr.ko` dies with a
firmware load error.

Pass `CROSS_COMPILE` to `build-image-arch.sh` as well: `modules_install
INSTALL_MOD_STRIP=1` invokes `$(CROSS_COMPILE)strip`, and the host `strip` aborts
on aarch64 objects ("Unable to change the format of this file"). The DMA
either/or of `AGENTS.md` guardrail 7 is applied automatically and is
version-aware: on `>= 7.4` `oot-dma` is skipped and in-tree `sun6i-dma.ko` is
kept; only on 7.3.x is `sunxi-dma.ko` installed and the in-tree module deleted.

Frequently used switches: `TARGET_IMG`, `KREL`/`KVER`, `NO_DOWNLOAD=1`,
`ENABLE_SSHD` (default **on**: Arch ships sshd enabled and `ROOT_PASSWORD` defaults
to `arch` for both `root` and `alarm`; the tarball carries **no** host keys, so
`sshdgenkeys.service` — pulled in by `sshd.service`'s `Wants=` — runs `ssh-keygen -A`
on first boot and nothing is shared between images), `PKGET_HOLD` (default
`linux-aarch64* linux-firmware*`, the `IgnorePkg` list), `IMAGE_HOSTNAME` (never
`HOSTNAME` — bash exports the build machine's name there), `EXTRAARGS` (default
`cma=256M cpuidle.off=1`), `WANT_INITRD=1` (only meaningful on an aarch64 host),
`INITRD_SRC`, `WITH_NPU` (default **1**: fetch + install the VIPLite 2.0 runtime,
pass `WITH_NPU=0` for anything you publish), `NPU_DIR` (pre-staged runtime
directory). Full list in the script header.

The NPU fetch is not optional infrastructure: `vipcore.ko` only creates
`/dev/vipcore`, so without `libNBGlinker.so` + `libVIPhal.so` no user on the
image can run a model. It is fetched by default for that reason, `CROSS_COMPILE`
is forwarded so `vpm_run` gets built too, and a fetch failure only warns instead
of killing the image build.

---

## 5. Host-side verification before any board

The script self-verifies at the end. Confirm all of these in its output:

- [ ] `uImage` `< 28 MiB`, and **both** legacy headers report `Header CRC: OK`
      and `Data CRC: OK`; `Image Type: arm ...` (32-bit container).
- [ ] Partition starts at sector `65536`; blob region is byte-identical to its
      source: `dd if=$IMG bs=512 skip=16 count=35504 | sha256sum`.
- [ ] ext4 superblock UUID == the UUID in `/etc/fstab` (a mismatch makes
      `systemd-fstab-generator` stall for 90 s).
- [ ] `/etc/machine-id` is 0 bytes and `/etc/ssh/ssh_host_*` is absent (keys come
      from `sshdgenkeys.service` on first boot); `sshd`, `getty@ttyS0` and
      `aic8800-bt` are enabled in `multi-user.target.wants`.
- [ ] `orangepiEnv.txt` contains no `#` lines and **no** `rootdev=`: the kernel must
      receive `root=PARTUUID=` resolved by `boot.cmd`, because mainline enumerates
      the TF slot as `mmcblk2`, not `mmcblk0`.
- [ ] `/home/alarm` still owned `1000:1000` (proof the uid range was mapped).
- [ ] `sha256` sidecar written next to the image.
- [ ] `IgnorePkg` landed inside `[options]`: `pacman -Q --config <staged>/etc/pacman.conf`
      prints no `directive 'IgnorePkg' in section '<repo>' not recognized` warning.
- [ ] Mainline images only: every OOT `.ko` under
      `/usr/lib/modules/<KREL>/extra` carries the expected `vermagic`,
      `powervr.ko` + `sun6i-dma.ko` are installed, and `/usr/lib/firmware/{powervr,aic8800}`
      are populated (`debugfs -R "ls ..."`).
- [ ] NPU images: the line `NPU userspace in image: libNBGlinker.so libVIPhal.so
      vpm_run` matches `WITH_NPU`, and dumping one blob back out
      (`debugfs -R "dump /usr/lib/libNBGlinker.so"`) reproduces the pinned SHA256.

`tar: Ignoring unknown extended header keyword
'LIBARCHIVE.xattr.security.capability'` and the skipped `./dev` entries are
expected: device nodes cannot be created inside a user namespace and the board's
devtmpfs populates `/dev` at boot.

---

## 6. Board acceptance still owed (AGENTS.md guardrail 1)

No image from this script is "verified" until it cold-boots on hardware:

> **Partial pass, 2026-12-25.** Mainline `7.4.0-sun60i-net+` + this rootfs boots on
> the board: `root=PARTUUID=` mounted `/dev/mmcblk2p1` with **no initramfs**, systemd
> reaches `running`, `powervr` loads `rogue_36.56.104.183_v1.fw` and initialises
> `/dev/dri` minor 0, and `verify-board.sh` reports **14 PASS / 2 WARN / 0 FAIL** with
> zero kernel warnings. That boot used Legacy headers repaired in RAM plus hand-written
> bootargs, so it proves kernel + DTB + root resolution + userspace — **not** item 1,
> the artifact's own `boot.scr` path. Full ledger: `docs/archlinux-port-guide.md` §8.

1. Serial cold boot with `tools/serial/serial_daemon.py` +
   `tools/serial/boot_test.sh`, then `scripts/verify-board.sh` on the board —
   including its Arch branch (`pacman -Dk`, `pacman -Qkk`) — with zero
   `WARNING`/`BUG`/`Oops`. Keep the known-good card untouched.
2. `install-safe-arch.sh` side-by-side install and a manual `orangepiEnv.txt`
   switch **with rollback rehearsed** — only after the above passes.
3. `hciattach_opi` cold-boot attach success rate (Debian needed a second
   `btwrite` pulse occasionally).
4. PowerVR: `powervr.ko` and `rogue_36.56.104.183_v1.fw` are already in the
   image, and on-board the driver reaches `FW version v1.1` +
   `Initialized powervr 1.0.0 ... on minor 0`. Still owed: open-source
   Vulkan/Zink against Arch's Mesa version and `sunxi-drm` as Xorg `PrimaryGPU`
   (`10-sunxi-drm.conf` is preinstalled).
5. NPU: the image now ships `libNBGlinker.so` + `libVIPhal.so` + `vpm_run`.
   Verify `ls -l /dev/vipcore` appears without any manual `modprobe` (udev resolves
   the `of:N*T*Callwinner,npu` alias), and that `vpm_run` runs a model whose
   `Target:` is `0x1000003b`. Compiling new NBG is still vendor-gated (ACUITY).

---

## 7. Arch-specific traps

- **`IgnorePkg` must sit inside `[options]`, and it must cover firmware too.**
  `/etc/pacman.conf` carries `IgnorePkg = linux-aarch64* linux-firmware*`
  (`PKGET_HOLD`). `linux-aarch64*` is the ALARM generic kernel family whose
  `/boot/Image`, `initramfs-linux.img` and `dtbs/` are inert here; `linux-firmware*`
  owns `/usr/lib/firmware`, which is exactly where the PowerVR `rogue_*.fw` and the
  AIC8800D80 blobs live. Keep the packages **installed** but ignored: removing them
  makes `pacman -Qkk` report missing files, which `verify-board.sh` relies on. No
  pacman hook on purpose — a hook that rewrites the boot path during an upgrade is
  exactly what guardrail 3 forbids.
- **Appending `IgnorePkg` silently loses the protection.** The base file's last
  section is `[aur]`, so `printf ... >> /etc/pacman.conf` puts the directive in the
  wrong section: pacman prints
  `config file /etc/pacman.conf, line 94: directive 'IgnorePkg' in section 'aur' not recognized`
  and `-Syu` fails; where that warning is treated as noise, `/boot` protection is
  simply gone. The builder now inserts after `^\[options\]` and hard-fails both when
  `[options]` is missing and when a post-insert scan finds the directive in any other
  section. Make any idempotency guard match the **directive**
  (`^[[:space:]]*IgnorePkg[[:space:]]*=`), never the comment marker: the marker says
  `orangepi4pro-mainline`, which does not contain the substring `opi4pro`, so the
  original `grep -q 'opi4pro'` never matched and every run appended another line.
- **No Landlock in the kernel breaks `pacman -Syu`.** pacman 7 sandboxes scriptlet
  execution with Landlock, and `CONFIG_SECURITY_LANDLOCK` has **no `default y`**
  (it only `depends on SECURITY`), so an unlisted defconfig silently drops it and
  the upgrade dies with libalpm's
  `restricting filesystem access failed because Landlock is not supported by the kernel!`
  followed by `switching to sandbox user 'alpm' failed!`. Fix at the root with
  `CONFIG_SECURITY_LANDLOCK=y` in `configs/orangepi4pro_defconfig` (`CONFIG_LSM`'s
  default already lists `landlock`); note it also selects `SECURITY_NETWORK` and
  `SECURITY_PATH`, which change core struct layouts, so rebuild the OOT modules
  after enabling it. The documented interim escape hatches are
  `DisableSandboxFilesystem` and `--disable-sandbox`.
- **`cpuidle.off=1` is not decoration.** A thermal cpufreq transition racing PSCI
  `CPU_SUSPEND` oopses the kernel on the idle task (11–14 min into Ethernet
  load). Removing it needs active cooling **and** the AXP8191 voltage-stepping
  fix; the middle ground is disabling only idle states 1/2.
- **Initramfs.** `boot.scr` always loads `/boot/uInitrd`, so a valid container
  must exist; MMC and ext4 are built in, so an empty cpio archive is a correct
  "nothing to do". Run `mkinitcpio` on the **board** only, and never add
  `autodetect` to the preset's config (it would probe the build machine).
- **Networking.** The Arch base image runs `systemd-networkd` +
  `systemd-resolved`; keep `/etc/resolv.conf` as the stub symlink rather than a
  static file. Wi-Fi/Bluetooth userspace (`networkmanager`, `bluez`) is not in
  the minimal base — the image's `/root/README-opi4pro-arch.txt` lists it.
- **`debugfs -R "stat /path"` exits 0 even when the file does not exist.** Any
  existence check in the build script has to grep the output for `Inode:`; a
  status-code check silently reports every file as present (this once claimed the
  NPU blobs were in an image built with `WITH_NPU=0`). Same reason the boot checks
  `dump` the file and test the local path.
- **Privacy.** Root and `alarm` share the `arch` password and `alarm` is in
  `wheel`; never flash a card onto a network without changing it, and keep
  machine-local paths/IPs in `.env.local` (guardrail 10).
- **`hciattach -n` must not be `Type=oneshot`.** The attach helper ends with
  `hciattach_opi -n`, i.e. it stays in the foreground for the life of the
  controller, so a `oneshot` + `RemainAfterExit=yes` unit never finishes its job:
  `multi-user.target` waits forever, `is-system-running` stays `starting`, and
  because the unit is `Before=bluetooth.service` everything above it stalls too.
  Use `Type=simple` + `Restart=on-failure`. This cost a whole debug pass because
  the symptom (system never reaches `running`) points nowhere near the unit file.
- **`verify-board.sh` judgement must come from sysfs, not from optional packages.**
  Under `set -euo pipefail`, `VAR="$(lsusb | grep -c ... | wc -l || echo 0)"` yields
  *two* lines on a rootfs without `usbutils` (`wc` prints `0` and `pipefail` still
  trips on the 127, so `|| echo 0` fires too) — `[ "$VAR" -gt 0 ]` then dies with
  `integer expected` and USB gets reported as 0 controllers. Count
  `/sys/bus/usb/devices/usb*` instead, and keep "userspace missing" distinct from
  "hardware absent" in the message (Arch's minimal base has no `bluez`, so `hci0`
  attaches but never gets raised).
- **Bench RAM-patching has three ways to lie to you.** `mw.b` parses bare numbers as
  **hex**, so always write `0x`-prefixed values (decimal `122` silently became
  `0x22` and produced a genuine `Bad Header Checksum`). Legacy header fields are
  big-endian while `mw.l` writes little-endian, so patch `ih_hcrc` byte-by-byte with
  `mw.b`. And a manual `bootm` needs `fdt addr` + `fdt resize` first, or `/chosen`
  cannot be built and you get `FDT creation failed! hanging...` with only a power
  cycle out. Note `boot.cmd` loads `uInitrd` and passes it unconditionally — skipping
  the file is not an option, because stale RAM at `ramdisk_addr_r` gets parsed as an image.
- **Sanity-check serial captures by byte rate.** 115200 8N1 cannot exceed ~11.5 KB/s
  and CH340-class parts top out near 2 Mbps (~200 KB/s). A capture arriving faster is
  link artefact or re-delivery, not board output — one 8 s window once "showed" 2.87 MB
  of a command that `help` proved did not exist on that U-Boot. Corroborate with a
  sentinel string round-trip before believing a flood, and expect the occasional
  truncated line even when the console is otherwise healthy.
- **Dropping `HCIATTACH_OPI` breaks Bluetooth silently.** `aic8800-bt.service` is
  enabled unconditionally, but `/usr/bin/hciattach_opi` is only copied when the
  variable points at the vendor binary; otherwise the build prints a single
  footnote line and the unit fails on first boot with "hciattach_opi not found"
  (and because it is `Before=bluetooth.service`, that failure is very visible).
  Check the log for `==> Installing hciattach_opi` — its absence means the image
  has no Bluetooth, whatever the summary says.
- **Verifying the finished image: `debugfs` needs a whole filesystem.** A truncated
  partition slice fails with `Can't read a block bitmap`; either extract the full
  partition or scan the raw image directly (`tools/inimgscan.py` locates and validates
  Legacy containers inside the `.img`, `tools/imgcheck.py` does the same for extracted
  files). Do not treat "the build log looked fine" as evidence about the bytes that
  shipped.
