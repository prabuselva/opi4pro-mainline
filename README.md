# Orange Pi 4 Pro (Allwinner A733 / `sun60iw2`) — Mainline Linux 7.4 Port

**English** | [简体中文](README_zh.md)

[![Kernel](https://img.shields.io/badge/Linux-7.4.0--sun60i--net%2B-blue)](https://github.com/wzk4work/linux-allwinner-a733)
[![Board](https://img.shields.io/badge/Board-Orange%20Pi%204%20Pro%20(A733)-orange)](https://github.com/wzk4work/orangepi4pro-mainline)
[![License](https://img.shields.io/badge/License-GPL--2.0--only-green)](LICENSE)

Mainline-first **Linux 7.4** kernel bring-up kit for **Orange Pi 4 Pro** (**Allwinner A733 / `sun60iw2`**, 6× Cortex-A55 + 2× Cortex-A76, **4 GiB** LPDDR5 (no on-board eMMC), 26 MHz crystal, AXP8191 PMIC), matching vendor BSP `6.6.98` peripheral coverage with **zero kernel `WARNING`/`BUG`/`Oops`** from cold boot through NPU inference, audio playback/capture, and desktop session startup — now leveraging upstream Linux 7.4's **mainline `pinctrl-sun60i-a733`** and **mainline `sun6i-dma`** (`oot-dma` retired!).

> **Companion Kernel Repository**: [`wzk4work/linux-allwinner-a733`](https://github.com/wzk4work/linux-allwinner-a733) (branch `a733-7.4`, rebased cleanly onto upstream `v7.4` with zero diff in `drivers/pinctrl/` and `drivers/dma/`; `a733-7.3` remains archived for `7.3.x`).

---

## Architecture & Repository Layout

This project uses a **mainline-first + minimal out-of-tree (OOT)** architecture:
- **In-tree (`linux-allwinner-a733`)**: Complete `sun60iw2` CCU / R-CCU / RTC-CCU, mainline `sun55i-pck-600` power domains, **mainline `pinctrl-sun60i-a733` + `pinctrl-sun55i-a523-r`**, **mainline `sun6i-dma` (A733)**, AXP8191 PMIC, GMAC210 + YT8531 Ethernet, USB 2.0/3.1 + Cadence Combophy, PCIe RC, 5-zone thermal, big.LITTLE CPUFreq, mainline **PowerVR GPU** (`drivers/gpu/drm/imagination` with BVNC `36.56.104.183`), AIC8800 Wi-Fi 6 / BT LPM, and `CONFIG_DRM_ETNAVIV=m`.
- **Out-of-tree (`oot/` in this repo)**: Vendor-specific Allwinner / VeriSilicon IP modules ported to Linux 7.4 APIs (dual-compatible with 7.3): `sunxidrm`, `vipcore`, `sunxi-ve`, `snd_soc_sunxi_*`, `snd_soc_es8323` (`oot-dma` is only needed on `7.3.x`, automatically skipped on `7.4+`).

```text
orangepi4pro-mainline/
├── configs/
│   ├── orangepi4pro_defconfig   # Reproducible Linux 7.3.6 defconfig (uImage < 24 MiB)
│   └── xorg/10-sunxi-drm.conf   # Dual-DRM PrimaryGPU selection for sunxi-drm + powervr
├── oot/                         # Portable Linux 7.3 OOT driver sources
│   ├── oot-inc/                 # Allwinner BSP headers & minimal 7.3 compatibility shims
│   ├── oot-dma/                 # A733 DMA v106 driver (replaces incompatible sun6i-dma)
│   ├── oot-drm/                 # DE352 + VO0/VO1 + TCON3/4 + HDMI 2.0 DRM driver
│   ├── oot-sound/               # ES8389 + HDMI dual-card ASoC drivers
│   ├── oot-ve/                  # CedarX VPU (ve/ve1/ve2)
│   └── oot-vipcore/             # VeriSilicon VIP9000 NPU (VIPLite 2.0.3.5-AW, rwsem-fixed)
├── scripts/
│   ├── build-kernel.sh          # Build Image, 32-bit uImage (< 28 MiB check), DTB, modules
│   ├── build-oot.sh             # Build all OOT modules in dependency order
│   ├── fetch-firmware.sh        # Fetch & SHA256-verify official PowerVR firmware
│   └── install-safe.sh          # Side-by-side install (NEVER touches orangepiEnv.txt)
└── docs/
    └── porting-guide.md         # Full porting retrospective & 15 hardware/kernel pitfalls (CN)
```

---

## Hardware Support Matrix (Cold-Boot Verified on `7.4.0-sun60i-net+`)

| Subsystem | Driver Strategy | Auto-load | Verified Result |
| :--- | :--- | :---: | :--- |
| **CPU / SMP / CPUFreq** | Mainline `cpufreq-dt` + `sun60iw2` CCU | Yes | 8 cores online; A55 up to `1794 MHz`, A76 up to `2002 MHz` |
| **Pinctrl / GPIO / IRQ** | **Mainline `pinctrl-sun60i-a733` + `pinctrl-sun55i-a523-r`** (DT `allwinner,pinmux`) | Yes | 0 custom pinctrl drivers; all 165 pin groups & IRQ banks (`PB..PK`, `PL..PM`) verified |
| **Memory / TF Card / NVMe / ZRAM** | Mainline `sunxi-mmc` + `zram` | Yes | `3.7 GiB` usable RAM (`MemTotal = 3941052 kB`, 256 MiB CMA) on the **4 GiB / no-eMMC** variant, `465.8 GiB` NVMe behind PCIe RC, TF card (`sdc0`) hot-plug & SDXC cold boot verified |
| **Clocks / Power Domains / WDT** | `ccu-sun60iw2{,-r,-rtc}`, mainline `sun55i-pck-600` (11 PDs), `sunxi-wdt` | Yes | Upstream 7.4 `ccu_helper_wait_for_lock` atomic poll, 0 warnings, 16 s WDT |
| **PMIC / Thermal / SID / RTC** | `axp8191` (39 rails), `sun8i-thermal` (5 zones), `sunxi-sid`, `rtc-hym8563` | Yes | Calibrated `cpub/cpul/gpu/npu/ddr` sensors; `/dev/rtc0` working |
| **Gigabit Ethernet (`end0`)** | Mainline `dwmac-sun55i` (GMAC210 glue) + `motorcomm` YT8531 | Yes | `1000Mbps/Full` (`rgmii-rxid`, 125 MHz clk-out) |
| **USB 3.1 / 2.0 / 1.1** | `xhci-hcd`, `ehci`/`ohci`, Cadence Combophy, `onboard_usb_dev` | Yes | Bus 01–06 including 10 Gbps USB 3.1 root hub & onboard 4-port Hub |
| **PCIe RC** | Mainline `msi_create_parent_irq_domain` | Yes | Root bridge `1f6d:abcd (rev 01)` enumerated |
| **Wi-Fi 6 (`wlan0`)** | In-tree `aic8800_bsp` + `aic8800_fdrv` (adapted to 7.4 `cfg80211` `nl80211_key_type`) | Yes | 5 GHz Wi-Fi 6 80 MHz HE auto-connect, 0% packet loss |
| **Bluetooth 5.4 (`hci0`)** | `aic8800_btlpm` (`gpiod`) + `uart1` (1.5 Mbps) + 1.8 V `BLDO5/CLDO1` | Yes | Auto-attached `hci0 UP RUNNING` (HCI/LMP `0xd`), BLE scan OK |
| **PowerVR BXM-4-64 GPU** | Mainline `drivers/gpu/drm/imagination` (`powervr.ko`) + upstream firmware + Mesa `26.1.6` | Yes | `/dev/dri/card0` + `renderD128`; `BVNC=36.56.104.183`; **Vulkan 1.2 & Zink OpenGL/GLES verified on Debian 13 (`trixie-backports` Mesa `26.1.6`)** |
| **HDMI 2.0 + Desktop** | `sunxidrm.ko` (7.4 `atomic_create_state`) + `10-sunxi-drm.conf` | Yes | `/dev/dri/card1` (`HDMI-A-1` + `Writeback-1`), `lightdm` + `Xorg :0` + `xfce4-session` auto-start |
| **Dual Audio + Mainline DMA** | **Mainline `sun6i-dma.ko` (`allwinner,sun60i-a733-dma`)** + `snd_soc_es8323` (ES8389@`0x10`) + `snd_soc_sunxi_*` | Yes | `card 0: sndi2s4` + `card 1: allwinner-hdmi`; playback verified with mainline `sun6i-dma`, 0 lockups |
| **VIP9000 NPU** | `vipcore.ko` (VIPLite `2.0.3.5-AW`, `mmap_lock` write-lock fixed) | Yes | `/dev/vipcore` at 1008 MHz; `vpm_run` `sample.txt` & `yolov5.nb` PASS, **0 kernel `WARNING`** |
| **Mainline `etnaviv`** | `CONFIG_DRM_ETNAVIV=m` | Ready | Module loads cleanly; VIP9000 (`model=0x9000, pid=0x1000003b`) awaits upstream `etnaviv_hwdb.c` support |
| **CedarX VPU** | `sunxi-ve.ko` (`ve`/`ve1`/`ve2`) | Yes | `/dev/cedar_dev` auto-registered & openable |
| **TUN / Policy Routing / Netfilter** | Built-in `TUN`, `IP_MULTIPLE_TABLES`, `IPV6_MULTIPLE_TABLES` + `nf_tables`/`NAT`/`TPROXY`/`iptables` modules | Yes | `ip rule`, `ip -6 rule`, `nft`, and TUN transparent proxy verified out of the box (uImage `22.43 MiB < 28 MiB`) |

---

## Quick Start (Prebuilt Release — Safe Side-by-Side Install)

> [!IMPORTANT]
> The side-by-side install **never modifies `/boot/orangepiEnv.txt`**. Your vendor `6.6.98` kernel stays the default fallback — simply power-cycle at any time to return to `6.6.98`.

1. Download the prebuilt archive from [Releases](https://github.com/wzk4work/orangepi4pro-mainline/releases) and verify its checksum:
   ```bash
   sha256sum -c SHA256SUMS
   sudo tar -xzf orangepi4pro-linux-7.3.6-sun60i-net-r2.tar.gz -C /
   sudo depmod -a 7.3.6-sun60i-net+
   ```
2. Download the official PowerVR GPU firmware (not redistributed in Git/Release for license cleanliness):
   ```bash
   ./scripts/fetch-firmware.sh
   ```
3. Boot `7.3.6-sun60i-net+` from the U-Boot serial console (`115200 8N1`) to test safely before making it default:
   ```text
   mmc dev 2; mmc rescan; part list mmc 2
   load mmc 2:1 0x41000000 /boot/uImage-7.3.6-a733-test
   load mmc 2:1 0x43000000 /boot/dtb-7.3.6-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb
   fdt addr 0x43000000; fdt resize 65536
   setenv bootargs 'console=ttyS0,115200 earlycon=uart,mmio32,0x02500000 root=PARTUUID=<YOUR-ROOT-PARTUUID> rootfstype=ext4 rootwait rw panic=5 oops=panic'
   bootm 0x41000000 - 0x43000000
   ```
4. *(Optional)* Only after verifying everything on your board, switch `/boot/orangepiEnv.txt` to boot `7.3.6-sun60i-net+` by default:
   ```bash
   sudo cp /boot/uImage-7.3.6-a733-test /boot/uImage-7.3.6-sun60i-net+
   sudo cp /boot/uInitrd-7.3.6-a733-test /boot/uInitrd-7.3.6-sun60i-net+
   sudo mkdir -p /boot/dtb-7.3.6-sun60i-net+/allwinner
   sudo cp /boot/dtb-7.3.6-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb \
           /boot/dtb-7.3.6-sun60i-net+/allwinner/sun60i-a733-orangepi-4-pro.dtb
   sudo sed -i 's/^kernel_release=.*/kernel_release=7.3.6-sun60i-net+/' /boot/orangepiEnv.txt
   ```

---

## Building From Source

Can be built natively on the Orange Pi 4 Pro (`aarch64`) or cross-compiled on `x86_64` (`CROSS_COMPILE=aarch64-linux-gnu-`):

```bash
# 1. Clone both repositories side by side
git clone https://github.com/wzk4work/orangepi4pro-mainline.git
git clone --depth=1 -b a733-7.4 https://github.com/wzk4work/linux-allwinner-a733.git

cd orangepi4pro-mainline

# 2. Build kernel Image, 32-bit Legacy uImage (< 28 MiB), DTB, and in-tree modules
KERNEL_SRC=../linux-allwinner-a733 ./scripts/build-kernel.sh

# 3. Build OOT modules (automatically skips oot-dma on Linux >= 7.4)
./scripts/build-oot.sh

# 4. Install side-by-side on the board + fetch PowerVR firmware
./scripts/install-safe.sh
./scripts/fetch-firmware.sh
```

> **Note on U-Boot `uImage` constraints**: The vendor A733 U-Boot expects a **32-bit ARM Legacy uImage** (`mkimage -A arm`, NOT `-A arm64`) loaded at `0x41000000`, with DTB at `0x43000000`. Keep the uncompressed `uImage` strictly under **28 MiB** (`scripts/build-kernel.sh` enforces this automatically).

---

## Known Limitations & Upstream Notes

- **PowerVR Userspace Vulkan**: Verified end-to-end on **Debian 13 (Trixie)** with `mesa-vulkan-drivers` **`26.1.6-1~bpo13+1`** from `trixie-backports` (`PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 vulkaninfo --summary` detects `PowerVR B-Series BXM-4-64 MC1` / `0x36104183`, and Mesa Zink runs OpenGL 2.1 / GLES 2.0 on GPU hardware with 0 kernel warnings). Note that Debian 12's Mesa `22.3.6` is too old; see [`docs/debian13-upgrade-guide.md`](docs/debian13-upgrade-guide.md).
- **Mainline `etnaviv` for NPU**: Real hardware registers on A733 report **VeriSilicon VIP9000** (`chipModel=0x9000`, `chipRevision=0x9202`, `productID=0x1000003b`). Linux 7.3.6 `etnaviv_hwdb.c` currently only covers up to `0x8000`. Use `vipcore.ko` for hardware inference today; `CONFIG_DRM_ETNAVIV=m` is already enabled for future upstream work.
- **`sunxidrm.ko` module unloading**: Do not hot-unload `sunxidrm` at runtime (`rmmod sunxidrm`); reboot to test newly built `sunxidrm.ko`.
- **Early-boot GPIO bank dummy regulator logs**: Non-fatal `using dummy regulator` messages for early-boot GPIO banks (`PB..PJ`, `PL/PM`) and unconnected `Goodix-TS` are intentionally left as in vendor BSP to avoid introducing early-boot probe-defer hazards before `axp8191` probes.

---

## Documentation

- Detailed Chinese porting retrospective & 16 real-world hardware/kernel pitfalls: [`docs/porting-guide.md`](docs/porting-guide.md)
- Debian 12 → Debian 13 (Trixie) in-place upgrade, Mesa 26.1.6 PowerVR Vulkan/Zink verification & TF card cold-boot notes (CN): [`docs/debian13-upgrade-guide.md`](docs/debian13-upgrade-guide.md)

## License

- Kernel & OOT driver sources: **GPL-2.0-only** (see [`LICENSE`](LICENSE)).
- PowerVR GPU firmware (`rogue_36.56.104.183_v1.fw`) is fetched directly from upstream [`imagination/linux-firmware`](https://gitlab.freedesktop.org/imagination/linux-firmware) under its own redistributable firmware license.
- AIC8800 Wi-Fi/BT firmware is loaded from the existing Orange Pi rootfs (`/lib/firmware/aic8800D80`).
