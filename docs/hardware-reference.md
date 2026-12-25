# Hardware & Platform Reference — Orange Pi 4 Pro (Allwinner A733 / `sun60iw2`)

Concise engineering cheat sheet consolidated from real-hardware bring-up and debugging.

---

## 1. SoC & Board Specifications

| Item | Verified Hardware Value |
| :--- | :--- |
| **Board** | Orange Pi 4 Pro |
| **SoC** | Allwinner A733 (`sun60iw2` / `sun60iw2p1`) |
| **CPU** | 6× Cortex-A55 (`416–1794 MHz`) + 2× Cortex-A76 (`416–2002 MHz`) |
| **RAM** | **4 GiB** LPDDR5 — mainline `memory@40000000` `reg = <0x0 0x40000000 0x0 0x100000000>`, `MemTotal = 3941052 kB` (`~3.76 GiB` with `256 MiB` CMA) |
| **Storage** | TF Card (vendor `&sdc0` / U-Boot `mmc 0`; mainline enumerates it as **`mmcblk2`**) + PCIe NVMe (`465.8 GiB` Netac SSD, visible under `7.4`). **No on-board eMMC — this is the 4 GiB / no-eMMC variant** (confirmed 2026-12-25): the eMMC-shaped host `4022000.sdmmc` (vendor `mmc2`, `non-removable`, 8-bit) still `okay` + `initializes` but binds no device, and the second candidate `4023000.sdmmc` is `disabled` in the DTB |
| **Crystal** | `26 MHz` (`dcxo26M` → `24 MHz` `pll-ref` conversion in `ccu-sun60iw2-rtc`) |
| **PMIC** | X-Powers AXP8191 (39 regulator rails) |
| **Ethernet** | Allwinner GMAC210 (`dwmac-sun55i`) + Motorcomm YT8531 (`rgmii-rxid`, `125 MHz clk-out`) |
| **Wi-Fi / BT** | AIC8800D80 (SDIO 208 MHz on `&sdc1`, `C8A1:0082` / `C8A1:0182`; BT UART on `ttyS1` @ `1.5 Mbps`, `flow`) |
| **GPU** | Imagination PowerVR B-Series **BXM-4-64 MC1**, real silicon **BVNC = `36.56.104.183`** (`deviceID = 0x36104183`) |
| **NPU** | VeriSilicon **VIP9000** (`chipModel=0x9000`, `chipRevision=0x9202`, `chipDate=0x20230518`, `productID=0x1000003b`, `nnCoreCount=0x40211102`, `ecoID=0x05090009`) |
| **Audio** | ES8389 (`i2c-4` @ `0x10` when `PB8` high) + HDMI 2.0 Audio (`allwinner-hdmi`) |
| **Display** | Allwinner DE352 + VO0/VO1 + TCON3/4 + HDMI 2.0 (`sunxidrm.ko`) |
| **VPU** | Allwinner CedarX (`ve` / `ve1` / `ve2` → `/dev/cedar_dev`) |
| **RTC** | HYM8563 (`rtc-hym8563` → `/dev/rtc0`) |
| **PCIe** | Root Complex (`00:00.0 PCI bridge: 1f6d:abcd (rev 01)`) |
| **USB** | Cadence Combophy + USB 3.1 10 Gbps (`xhci-hcd`) + USB 2.0/1.1 (`ehci0/1`, `ohci0/1`) + onboard 4-port Terminus Hub (`1a40:0101`) |

---

## 2. Bootloader, Memory Map & Flash Layout

### U-Boot Memory Map (32-bit Legacy `uImage` / `uInitrd`)
| Region | Address | Notes |
| :--- | :--- | :--- |
| **Kernel `uImage`** | `0x41000000` | **MUST** use `mkimage -A arm` and stay **`< 28 MiB`** (`0x41000000..0x43000000` is only `32 MiB`) |
| **Device Tree (DTB)** | `0x43000000` | `fdt addr 0x43000000; fdt resize 65536` |
| **Ramdisk (`uInitrd`)** | `0x46000000` | **MUST** use `mkimage -A arm -T ramdisk` |
| **Debug UART (`uart0`)** | `0x02500000` | `115200 8N1`, `earlycon=uart,mmio32,0x02500000` |
| **Watchdog (WDT)** | `0x02050010` / `0x02050014` | U-Boot 16s arm: `mw.l 0x02050010 0x16aa0001; mw.l 0x02050014 0x16aa00b1` |

### Official Disk / SD / eMMC Boot Sector Layout
- Partition table: `dos` (MBR)
- `boot0_sdcard.fex`: `8 KiB` offset (`dd bs=8k seek=1 conv=notrunc`)
- `boot_package.fex`: `16400 KiB` offset (`dd bs=8k seek=2050 conv=notrunc`)
- Partition 1 (`ext4`, label `opi_root`): starts at sector `65536` (`32 MiB`)

---

## 3. Critical Hardware Quirks & Pin / Rail Assignments

| Component | Critical Detail |
| :--- | :--- |
| **`sunxi-pinctrl` (`2000000.pinctrl`)** | Uses `#gpio-cells = <3>`. **NEVER** add `gpio-hog` child nodes under `&pio` (causes entire pinctrl probe failure `-22`). Use root-level `regulator-fixed`. |
| **`PB8` (`gpio40`) — ES8389** | Must be driven high (`reg_pb8_en`) at boot so ES8389 responds at `i2c-4` `0x10` (otherwise drifts to `0x12`). |
| **`PK0..PK4` — Audio (`sndi2s4`)** | Wire `vcc-pk-supply = <&reg_bldo1>` on `&pio` to prevent `dummy regulator` log spam on every audio open/close. |
| **`BLDO5` (`0x2e`) & `CLDO1` (`0x2f`)** | Must stay locked at **`1.8V`** (`1800000 uV`) for `PG6..PG9` (`UART1` 1.5 Mbps Bluetooth). `&sdc1` uses `&reg_sdc0_vcc` (virtual 3.3V OCR) for `vmmc-supply` and `&reg_cldo1` for `vqmmc-supply`. |
| **`PF6` (`gpio-166`) — TF Card CD (`&sdc0`)** | High (`in hi`) when card inserted, low when removed. Must use `GPIO_ACTIVE_HIGH \| GPIO_PULL_UP`, `cd-debounce-delay-ms = <200>`, `max-frequency = <50000000>`, and delete `sd-uhs-sdr50/ddr50/sdr104`. |
| **`uart1..uart8`** | Must all specify `reg-shift = <2>; reg-io-width = <4>;` (omission causes 580k+ IRQ storm and RCU stall). |
| **DMA v106 (`4601000.dma-controller`)** | Per-channel IRQ regs (`0x134 + x*0x40`, `0x138 + x*0x40`), ARM64 CPU IRQ route `DMA+0x34 = 0xFF` (ch 0..7), MCU `DMA+0x38 = 0xFF00` (ch 8..15), 32G high-addr shifts `SRC << 11` / `DST << 15`, `PAUSE = BIT(0)`. Must use `sunxi-dma.ko`, never `sun6i-dma.ko`. |
| **PowerVR Firmware** | `/lib/firmware/powervr/rogue_36.56.104.183_v1.fw` (131,072 bytes), SHA-256: `1db1c399c17401d1f79d46c880db81c724d748c784d4639433b076aba2f9c0d2`. |
| **Dual DRM Xorg** | `powervr` claims `card0` (render-only), `sunxidrm` claims `card1` (HDMI KMS). `/etc/X11/xorg.conf.d/10-sunxi-drm.conf` selects `MatchDriver "sunxi-drm"` as `PrimaryGPU`. |
