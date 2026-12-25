# Orange Pi 4 Pro (Allwinner A733 / `sun60iw2`) — 主线 Linux 7.4 内核移植项目

[English](README.md) | **简体中文**

[![Kernel](https://img.shields.io/badge/Linux-7.4.0--sun60i--net%2B-blue)](https://github.com/wzk4work/linux-allwinner-a733)
[![Board](https://img.shields.io/badge/Board-Orange%20Pi%204%20Pro%20(A733)-orange)](https://github.com/wzk4work/orangepi4pro-mainline)
[![License](https://img.shields.io/badge/License-GPL--2.0--only-green)](LICENSE)

面向 **Orange Pi 4 Pro**（**全志 A733 / `sun60iw2`**，6× Cortex-A55 + 2× Cortex-A76，**4 GiB** LPDDR5（板载无 eMMC），26 MHz 晶振，AXP8191 PMIC）的**主线优先 Linux 7.4** 内核移植与构建套件。常用外设全面对标原厂 BSP `6.6.98`，从冷启动到 NPU 推理、双声卡播放、LightDM/XFCE4 桌面启动全程**零内核 `WARNING` / `BUG` / `Oops`**；并已全面切至上游 Linux 7.4 原生 **`pinctrl-sun60i-a733`** 与 **`sun6i-dma`**（成功移除 `oot-dma` 与 2,851 行自维护 pinctrl 代码）。

> **配套内核源码仓**：[`wzk4work/linux-allwinner-a733`](https://github.com/wzk4work/linux-allwinner-a733)（分支 `a733-7.4`，干净 `rebase` 于上游 `v7.4`，`drivers/pinctrl/` 与 `drivers/dma/` 与上游零差异；`a733-7.3` 分支继续保留用于 `7.3.x`）。

---

## 架构设计与目录结构

本项目采用 **“主线优先 + 最小化外置模块（OOT）”** 的混合架构：
- **内核树内（`linux-allwinner-a733`）**：完整 `sun60iw2` CCU / R-CCU / RTC-CCU、主线 `sun55i-pck-600` 电源域、**主线 `pinctrl-sun60i-a733` + `pinctrl-sun55i-a523-r`**、**主线 `sun6i-dma`（A733）**、AXP8191 PMIC、GMAC210 + YT8531 千兆以太网、USB 2.0/3.1 + Cadence Combophy、PCIe RC、5 温区温控、大小核 CPUFreq、**主线 PowerVR GPU**（`drivers/gpu/drm/imagination`，已注册真实硅片 BVNC `36.56.104.183`）、AIC8800 Wi-Fi 6 / BT LPM，以及 `CONFIG_DRM_ETNAVIV=m`。
- **树外模块（本仓库 `oot/`）**：针对全志/芯原专有 IP 按 Linux 7.4 API 适配的独立模块（同时向下兼容 7.3）：`sunxidrm`、`vipcore`、`sunxi-ve`、`snd_soc_sunxi_*`、`snd_soc_es8323`（`oot-dma` 仅在 `7.3.x` 需要，`7.4+` 自动跳过）。

```text
orangepi4pro-mainline/
├── configs/
│   ├── orangepi4pro_defconfig   # 可复现的 Linux 7.3.6 defconfig（uImage 严格 < 24 MiB）
│   └── xorg/10-sunxi-drm.conf   # 双 DRM（powervr + sunxi-drm）下指定 PrimaryGPU
├── oot/                         # 已去硬编码路径的 Linux 7.3 OOT 模块源码
│   ├── oot-inc/                 # 全志 BSP 头文件与极简 7.3 兼容垫片
│   ├── oot-dma/                 # A733 DMA v106 驱动（替代不兼容的 sun6i-dma）
│   ├── oot-drm/                 # DE352 + VO0/VO1 + TCON3/4 + HDMI 2.0 显示驱动
│   ├── oot-sound/               # ES8389 + HDMI 双声卡 ASoC 驱动
│   ├── oot-ve/                  # CedarX VPU 视频编解码驱动（ve/ve1/ve2）
│   └── oot-vipcore/             # 芯原 VIP9000 NPU（VIPLite 2.0.3.5-AW，已修 7.3 rwsem 写锁）
├── scripts/
│   ├── build-kernel.sh          # 编译 Image、32 位 Legacy uImage（含 < 28 MiB 红线检查）、DTB 与模块
│   ├── build-oot.sh             # 按依赖顺序编译全部 OOT 模块（自动传入 oot-drm 符号表）
│   ├── fetch-firmware.sh        # 从上游拉取官方 PowerVR 固件并校验 SHA256
│   └── install-safe.sh          # 旁路安全安装脚本（绝不修改 orangepiEnv.txt）
└── docs/
    └── porting-guide.md         # 完整移植复盘与 15 大硬件/内核踩坑记录
```

---

## 外设支持矩阵（`7.4.0-sun60i-net+` 冷启动实测通过）

| 子系统 | 驱动方案 | 冷启动自动加载 | 实机实测结果 |
| :--- | :--- | :---: | :--- |
| **CPU / SMP / CPUFreq** | 主线 `cpufreq-dt` + `sun60iw2` CCU | 是 | 8 核全上线；A55 最高 `1794 MHz`，A76 最高 `2002 MHz` |
| **Pinctrl / GPIO / IRQ** | **主线 `pinctrl-sun60i-a733` + `pinctrl-sun55i-a523-r`**（DT `allwinner,pinmux`） | 是 | 零自维护 pinctrl 源码；165 组引脚与全部 IRQ bank（`PB..PK`、`PL..PM`）验证通过 |
| **内存 / TF 卡 / NVMe / ZRAM** | 主线 `sunxi-mmc` + `zram` | 是 | **4 GiB / 无 eMMC** 版本实测 `3.7 GiB` 可用内存（`MemTotal = 3941052 kB`，256 MiB CMA），PCIe RC 下挂 `465.8 GiB` NVMe，TF 卡槽（`sdc0`）热插拔与 SDXC 冷启已验证 |
| **时钟 / 电源域 / 看门狗** | `ccu-sun60iw2{,-r,-rtc}`、主线 `sun55i-pck-600` (11 PD)、`sunxi-wdt` | 是 | 上游 7.4 已原生合入 `ccu_helper_wait_for_lock` 原子轮询，零告警，16 秒硬件看门狗 |
| **PMIC / 温控 / SID / RTC** | `axp8191` (39 路稳压)、`sun8i-thermal` (5 温区)、`sunxi-sid`、`rtc-hym8563` | 是 | `cpub/cpul/gpu/npu/ddr` 校准温区读数正常；`/dev/rtc0` 读写正常 |
| **千兆以太网 (`end0`)** | 主线 `dwmac-sun55i`（GMAC210 胶水）+ `motorcomm` YT8531 | 是 | `1000Mbps/Full`（`rgmii-rxid`，125 MHz 时钟输出） |
| **USB 3.1 / 2.0 / 1.1** | `xhci-hcd`、`ehci`/`ohci`、Cadence Combophy、`onboard_usb_dev` | 是 | Bus 01–06 全识别（含 10 Gbps USB 3.1 根集线器与板载 4 口 Hub） |
| **PCIe RC** | 主线 `msi_create_parent_irq_domain` | 是 | 成功枚举根桥 `1f6d:abcd (rev 01)` |
| **Wi-Fi 6 (`wlan0`)** | 树内集成 `aic8800_bsp` + `aic8800_fdrv`（已适配 7.4 `nl80211_key_type`） | 是 | 5 GHz Wi-Fi 6 80 MHz HE 开机自动连接，0% 丢包 |
| **蓝牙 5.4 (`hci0`)** | `aic8800_btlpm` (`gpiod`) + `uart1` (1.5 Mbps) + 1.8V `BLDO5/CLDO1` | 是 | 开机自动附着 `hci0 UP RUNNING`（HCI/LMP `0xd`），BLE 扫描正常 |
| **PowerVR BXM-4-64 GPU** | 主线 `drivers/gpu/drm/imagination` (`powervr.ko`) + 官方开源固件 + Mesa `26.1.6` | 是 | `/dev/dri/card0` + `renderD128`；`BVNC=36.56.104.183`；**Debian 13 (`trixie-backports` Mesa `26.1.6`) 实测跑通 Vulkan 1.2 与 Zink OpenGL/GLES** |
| **HDMI 2.0 + 桌面** | `sunxidrm.ko`（已适配 7.4 `atomic_create_state`）+ `10-sunxi-drm.conf` | 是 | `/dev/dri/card1` (`HDMI-A-1` + `Writeback-1`)，`lightdm` + `Xorg :0` + `xfce4-session` 自动启动 |
| **双声卡 + 主线 DMA** | **主线 `sun6i-dma.ko`（`allwinner,sun60i-a733-dma`）** + `snd_soc_es8323` (ES8389@`0x10`) + `snd_soc_sunxi_*` | 是 | `card 0: sndi2s4` + `card 1: allwinner-hdmi`；主线 `sun6i-dma` 音频播录压测通过，无 CPU 锁死 |
| **VIP9000 NPU** | `vipcore.ko`（VIPLite `2.0.3.5-AW`，已修 `mmap_lock` 写锁） | 是 | `/dev/vipcore` (1008 MHz)；`vpm_run` `sample.txt` 与 `yolov5.nb` PASS，**0 内核 `WARNING`** |
| **主线 `etnaviv`** | `CONFIG_DRM_ETNAVIV=m` | 模块就绪 | 模块可正常加载；VIP9000 (`model=0x9000, pid=0x1000003b`) 待上游 `etnaviv_hwdb.c` 合入支持 |
| **CedarX VPU** | `sunxi-ve.ko` (`ve`/`ve1`/`ve2`) | 是 | `/dev/cedar_dev` 自动注册且可正常打开 |
| **TUN / 策略路由 / Netfilter** | 内建 `TUN`、`IP_MULTIPLE_TABLES`、`IPV6_MULTIPLE_TABLES` + `nf_tables`/`NAT`/`TPROXY`/`iptables` 模块 | 是 | `ip rule`、`ip -6 rule`、`nft` 与 TUN 透明代理开箱即用（uImage `22.43 MiB < 28 MiB`） |

---

## 快速体验（预编译 Release — 安全旁路安装）

> [!IMPORTANT]
> 旁路安装**不会修改 `/boot/orangepiEnv.txt`**。原厂 `6.6.98` 内核始终作为默认安全回退项保留，任何时候断电重启即可回到 6.6。

1. 从 [Releases](https://github.com/wzk4work/orangepi4pro-mainline/releases) 下载预编译包并校验 SHA256：
   ```bash
   sha256sum -c SHA256SUMS
   sudo tar -xzf orangepi4pro-linux-7.3.6-sun60i-net-r2.tar.gz -C /
   sudo depmod -a 7.3.6-sun60i-net+
   ```
2. 拉取官方 PowerVR GPU 固件（为保持许可证洁净，固件不直接打包在 Git/Release 中）：
   ```bash
   ./scripts/fetch-firmware.sh
   ```
3. 通过串口（`115200 8N1`）进入 U-Boot 手动旁路引导 `7.3.6-sun60i-net+` 进行验证：
   ```text
   mmc dev 2; mmc rescan; part list mmc 2
   load mmc 2:1 0x41000000 /boot/uImage-7.3.6-a733-test
   load mmc 2:1 0x43000000 /boot/dtb-7.3.6-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb
   fdt addr 0x43000000; fdt resize 65536
   setenv bootargs 'console=ttyS0,115200 earlycon=uart,mmio32,0x02500000 root=PARTUUID=<你的根分区PARTUUID> rootfstype=ext4 rootwait rw panic=5 oops=panic'
   bootm 0x41000000 - 0x43000000
   ```
4. *（可选）* 确认所有业务满足预期后，再将默认启动内核切换为 `7.3.6-sun60i-net+`：
   ```bash
   sudo cp /boot/uImage-7.3.6-a733-test /boot/uImage-7.3.6-sun60i-net+
   sudo cp /boot/uInitrd-7.3.6-a733-test /boot/uInitrd-7.3.6-sun60i-net+
   sudo mkdir -p /boot/dtb-7.3.6-sun60i-net+/allwinner
   sudo cp /boot/dtb-7.3.6-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb \
           /boot/dtb-7.3.6-sun60i-net+/allwinner/sun60i-a733-orangepi-4-pro.dtb
   sudo sed -i 's/^kernel_release=.*/kernel_release=7.3.6-sun60i-net+/' /boot/orangepiEnv.txt
   ```

---

## 从源码编译

支持在 Orange Pi 4 Pro 本机（`aarch64`）原生编译，或通过 `CROSS_COMPILE=aarch64-linux-gnu-` 在 `x86_64` 主机上交叉编译：

```bash
# 1. 并排克隆主仓与内核源码仓
git clone https://github.com/wzk4work/orangepi4pro-mainline.git
git clone --depth=1 -b a733-7.4 https://github.com/wzk4work/linux-allwinner-a733.git

cd orangepi4pro-mainline

# 2. 编译内核 Image、32 位 Legacy uImage（< 28 MiB）、DTB 与树内模块
KERNEL_SRC=../linux-allwinner-a733 ./scripts/build-kernel.sh

# 3. 按依赖顺序编译 OOT 模块（Linux >= 7.4 自动跳过 oot-dma）
./scripts/build-oot.sh

# 4. 在板端执行旁路安装并拉取 PowerVR 固件
./scripts/install-safe.sh
./scripts/fetch-firmware.sh
```

> **关于 U-Boot `uImage` 的硬性限制**：全志 A733 原厂 U-Boot 使用 **32 位 ARM Legacy uImage** 引导路径，打包时必须使用 `mkimage -A arm`（不可用 `-A arm64`）；加载地址 `0x41000000` 与 DTB 地址 `0x43000000` 之间仅留 `32 MiB`，因此未压缩 `uImage` 必须严格小于 **28 MiB**（`scripts/build-kernel.sh` 已内置自动校验）。

---

## 已知限制与上游进展

- **PowerVR 用户态 Vulkan**：已在 **Debian 13 (Trixie)** + `trixie-backports` 的 `mesa-vulkan-drivers` **`26.1.6-1~bpo13+1`** 下完整跑通（`PVR_I_WANT_A_BROKEN_VULKAN_DRIVER=1 vulkaninfo --summary` 直接识别 `PowerVR B-Series BXM-4-64 MC1` / `0x36104183`，Mesa Zink OpenGL/GLES 实机硬件执行零告警）。Debian 12 自带 Mesa `22.3.6` 过旧，升级步骤见 [`docs/debian13-upgrade-guide.md`](docs/debian13-upgrade-guide.md)。
- **主线 `etnaviv` 支持 NPU**：实机读取 A733 NPU 寄存器为 **VeriSilicon VIP9000**（`chipModel=0x9000`、`chipRevision=0x9202`、`productID=0x1000003b`），而 Linux 7.3.6 主线 `etnaviv_hwdb.c` 目前最高仅支持到 `0x8000`。当前推理使用 `vipcore.ko`，内核同时已开启 `CONFIG_DRM_ETNAVIV=m` 便于后续对接上游。
- **`sunxidrm.ko` 模块卸载**：不建议在运行期直接热卸载 `rmmod sunxidrm`，更新该模块后请正常重启验证。
- **开机早期 GPIO bank 的 `dummy regulator` 提示**：开机 `t=0.99s~3.45s` 时其余 GPIO bank（`PB..PJ`、`PL/PM`）与未接屏时 `Goodix-TS` 的非致命 `using dummy regulator` 日志与原厂 BSP 行为一致，刻意保留以免在 `axp8191` 探针前引入早期启动依赖风险。

---

## 移植文档

- 完整移植过程复盘、根因分析与 16 大硬件/内核踩坑记录：[`docs/porting-guide.md`](docs/porting-guide.md)
- Debian 12 原地升级 Debian 13 (Trixie)、Mesa 26.1.6 PowerVR Vulkan/Zink 实测与 TF 卡引导避坑指南：[`docs/debian13-upgrade-guide.md`](docs/debian13-upgrade-guide.md)

## 许可证

- 内核与 OOT 驱动源码：**GPL-2.0-only**（见 [`LICENSE`](LICENSE)）。
- PowerVR GPU 固件（`rogue_36.56.104.183_v1.fw`）由脚本从上游 [`imagination/linux-firmware`](https://gitlab.freedesktop.org/imagination/linux-firmware) 拉取，遵循其原有再分发许可。
- AIC8800 Wi-Fi/BT 固件直接复用 Orange Pi 系统内置的 `/lib/firmware/aic8800D80`。
