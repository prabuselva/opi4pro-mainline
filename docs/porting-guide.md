# Orange Pi 4 Pro (Allwinner A733) 移植 Linux 7.3.6 内核完整复盘与避坑指南

日期：2026-11-28

适用平台：Orange Pi 4 Pro（Allwinner A733 / `sun60iw2`，6× Cortex-A55 + 2× Cortex-A76，4 GiB LPDDR5，26 MHz 晶振，AXP8191 PMIC）

目标成果：在保留原厂 `6.6.98-sun60iw2-cve98432` 安全回退的前提下，将主线 **Linux `7.3.6-sun60i+`** 完整移植并实机跑通全部常用外设与扩展能力（含千兆以太网、Wi-Fi 6、蓝牙 5.4、USB 2/3、PCIe RC、PowerVR BXM-4-64 GPU、VIP9000 NPU + YOLOv5、HDMI 2.0 + LightDM/XFCE4 桌面、ES8389 + HDMI 双声卡与 DMA 播录、VPU、RTC、5 温区与 2.002 GHz 大小核调频），实现**冷启动全自动加载且零内核告警**。

---

## 一、总体架构与移植策略

### 1.1 为什么不能直接套用主线？

Allwinner A733（`sun60iw2`）在 Linux 7.3 主线中尚未合入完整 SoC 支持，原厂 Debian 12 镜像运行的是深度魔改的 BSP `6.6.98-sun60iw2-cve98432`。如果一味重写所有专有 IP 驱动（如全志 DE352 显示引擎、HDMI 2.0、VIP9000 NPU、CedarX VPU），周期不可控；而如果全部硬搬 BSP，又失去了升到 7.3 主线的意义。

本次采用**“主线优先 + 精准补齐 + 模块化外置（OOT）”**的混合架构：

| 层次 | 策略 | 对应子系统 |
| :--- | :--- | :--- |
| **核心 SoC 与标准总线** | 尽量复用 7.3 主线驱动 + 补齐 `sun60iw2` 数据表/胶水层 | CCU/R-CCU/RTC-CCU、主线 `sun55i-pck-600` 电源域、`sun60iw2` Pinctrl、`axp8191` PMIC、`dwmac-sun55i` + `motorcomm`、`mv64xxx` I2C、`sunxi-mmc`、`xhci/ehci/ohci`、PCIe RC、`sun8i-thermal`、`cpufreq-dt`、`rtc-hym8563`、`sunxi-wdt` |
| **有主线开源替代的核心 IP** | 优先打通主线驱动 + 官方开源固件 | **PowerVR BXM-4-64 GPU**（主线 `drivers/gpu/drm/imagination` + 官方 `rogue_36.56.104.183_v1.fw`）；同时开启主线 `CONFIG_DRM_ETNAVIV=m` 调研 NPU |
| **无主线驱动的板载无线/全志专有 IP** | 按 Linux 7.3 API 最小侵入移植并编为 `.ko` 模块 | 树内集成 `aic8800_{bsp,fdrv,btlpm}`；`/lib/modules/7.3.6-sun60i+/extra/` 安装 `sunxidrm.ko`、`vipcore.ko`、`sunxi-ve.ko`、`sunxi-dma.ko` 与 5 个 `snd_soc_*` 音频模块 |

### 1.2 开发板与宿主机关键路径一览

- **内核源码仓库（板端）**：`<KERNEL_SRC> (`linux-allwinner-a733`)`（分支 `a733-7.3`，基于上游 `v7.3.6` 共 24 个递进提交）
- **内核构建目录（板端）**：`<BUILD_DIR>`
- **OOT 模块源码与头文件垫片（板端）**：
  - `oot/oot-inc/`（原厂 BSP 头文件 + `sunxi-sid.h` / `sunxi-iommu.h` / `sunxi-log.h` / `linux/of_gpio.h` 极简垫片）
  - `oot/oot-{drm,vipcore,ve,sound,dma}/`
- **已安装启动产物（板端 `/boot/`）**：
  - `/boot/uImage-7.3.6-a733-test`（`23.98 MiB`，`mkimage -A arm`）
  - `/boot/uInitrd-7.3.6-a733-test`（`14.82 MiB`，`mkimage -A arm -T ramdisk`）
  - `/boot/dtb-7.3.6-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb`（与 `/boot/sun60i-a733-orangepi-4-pro-7.3.6.dtb` 同步）
  - `/boot/config-7.3.6-sun60i+`
  - `/boot/orangepiEnv.txt`（**保持未修改**，默认仍指向 `6.6.98-sun60iw2-cve98432`）
- **Xorg 配置（板端）**：`/etc/X11/xorg.conf.d/10-sunxi-drm.conf`
- **GPU 固件（板端）**：`/lib/firmware/powervr/rogue_36.56.104.183_v1.fw`
- **宿主机串口自动化脚本**：`serial_daemon.py` + `sercmd.py` + `boot_736.sh`（串口 `/dev/ttyUSB0`，日志 `./boot.log`）

---

## 二、分阶段移植过程全记录

### Phase 0：最小系统启动、完整时钟/电源域与有线网络

1. **基线引导与核心修正（`995fa067b` → `e59fea253`）**：
   - 修正 `sun60iw2` CCU 数组越界、补齐 `PERI0`/`APB1`/`APB_UART` 与 A733 Pinctrl 寄存器布局。
   - 修正中断路由到 GICv3、`nmi_intc` 兼容串与 `r_ccu` 地址重叠问题；去除空的 `uart0` pinctrl；为 eMMC 提供固定电压供应，顺利挂载 `mmcblk1p1` 根文件系统。
   - 将全志 `twi-v101` 接入主线 `i2c-mv64xxx`，拉通 AXP8191 PMIC（39 路稳压器）并修复 `rtcldo` 使用 `fixed_ops`。
2. **千兆以太网 `end0` 打通（`be2c60870` → `b11d38f74`）**：
   - 给 `dwmac-sun55i` 补齐 `gmac-210` 胶水逻辑：先释放复位再写胶水寄存器，随后再脉冲一次 `stmmac_rst` 锁存 RGMII 模式。
   - 将 `gmac0` 总线时钟挂到 `200 MHz AHB`，确保 MDIO MDC 低于 `2.5 MHz`，配合 YT8531 `rgmii-rxid` + `125MHz clk-out` + `keep-pll-enabled` 与 `bldo1/2/5` 常开，实现千兆稳定联网（`<LAN-ETH-IP>`）。
3. **完整 CCU / R-CCU / RTC-CCU + 电源域 + 看门狗（`7c143f917`、`49d10648d`）**：
   - 移植完整 `ccu-sun60iw2.c`（310 时钟 / 121 复位）、`ccu-sun60iw2-r.c`（36 时钟 / 14 复位）、`ccu-sun60iw2-rtc.c`（26 MHz `dcxo26M` 正确换算 `pll-ref`），并修复 12 个 SDM PLL 的 `.common`/`.hw.init` 丢失问题。
   - 直接复用 Linux 7.3 主线 `CONFIG_SUN55I_PCK600=y` 驱动全部 11 个硬件电源域，并启用 `sunxi-wdt`（`/dev/watchdog0`）。

### Phase 1：SID、温控、大小核调频、LED 与存储

- 提交 `a6166196c`：打通 `sunxi-sid0`、5 温区校准 `sun8i-thermal`（`cpub/cpul/gpu/npu/ddr`）、big.LITTLE `cpufreq-dt`（A55 `416–1794 MHz`、A76 `416–2002 MHz` 实跑 **2.002 GHz**）、`PB6` 状态灯与 `sdc0/1/2`。

### Phase 2A：USB 2/3、PCIe RC、RTC 与 SDIO 枚举

- 提交 `772133298`、`024e92e2c`：
  - 打通 Cadence Combophy + **USB 3.1 10 Gbps (`xhci-hcd`, Bus 05/06)** + **USB 2.0/1.1 (`ehci0/1`, `ohci0/1`, Bus 01–04)** + 板载 4 口 Terminus Hub (`1a40:0101`)。
  - 将 PCIe RC 适配到 Linux 7.3 的 `msi_create_parent_irq_domain`，枚举出 `00:00.0 PCI bridge: 1f6d:abcd (rev 01)`。
  - 启用 `rtc-hym8563`（`/dev/rtc0`，`hwclock -r` 正常）。
  - 为 `r_pio` 补齐 `PM0..PM5` 并配置 `wlan_pwrseq`，`sdc1` 成功枚举 AIC8800D80 SDIO 设备（`C8A1:0082` / `C8A1:0182`）。

### Phase 2B：AIC8800D80 Wi-Fi 6 与蓝牙 5.4

- **Wi-Fi 6（`15e80201b`）**：将 `aic8800_bsp`、`aic8800_fdrv`、`aic8800_btlpm` 集成进内核树并适配 Linux 7.3 API（`cfg80211` `u64 cookie`、`ieee80211_mgmt.u.action.action_code`、`strscpy`、真 SHA256 绑定校验 `aic_bsp_verify.o`、`gpiod` 化重写 `aic8800_btlpm.c`）。`wlan0` 开机自动连接 5 GHz `<5GHz-WiFi-SSID>`（`540 Mbit/s`，`<LAN-WIFI-IP>`）。
- **蓝牙 5.4（`a286637e4`、`e336178f2`、`8c8fe5843`）**：
  - 修复 `uart1..uart8` 缺失 `reg-shift`/`reg-io-width` 引起的 58 万次级联中断风暴。
  - 借助自写 C 逻辑分析仪定位出 `BLDO5/CLDO1` 被拉高到 3.4V 导致 `PG7` 高电平阈值不匹配，锁定 `BLDO5/CLDO1` 为 1.8V 同时保留 `&sdc1` 3.3V 虚拟 OCR 后，开机由系统自带的 `orangepi-hardware-optimize` 自动执行 `hciattach_opi -n -s 1500000 /dev/ttyS1 aic`，`hci0` 自动 `UP RUNNING`（HCI/LMP `0xd`）并扫描到周边 8+ 台 BLE 设备。

### Phase 3：PowerVR BXM-4-64 GPU（主线开源驱动 + 官方固件）

- 提交 `15e80201b`、`a286637e4`：
  - 配置 `&gpu` DTS（`img,img-rogue`，`core/sys/mem` 时钟 600 MHz、`RST_BUS_GPU0`、`PD_GPU_TOP`、`&reg_dcdc4`）。
  - 主线 `powervr.ko` 首次上电无总线错误地读出 A733 真实硅片 **BVNC = `36.56.104.183`**（并非文档里常见的 `36.53.104.796`）。
  - 从 `gitlab.freedesktop.org/imagination/linux-firmware` (`powervr` 分支) 获取完全匹配的开源固件 `rogue_36.56.104.183_v1.fw`（128 KiB），并在 `drivers/gpu/drm/imagination/{pvr_device.c,pvr_drv.c}` 注册 `PVR_PACKED_BVNC(36, 56, 104, 183)`。
  - 开机自动加载固件（`FW version v1.1 build 6976702 OS`）并注册 `/dev/dri/card0` + `/dev/dri/renderD128`；用户态直接调用 `DRM_IOCTL_PVR_DEV_QUERY`、`DRM_IOCTL_PVR_CREATE_BO`、`DRM_IOCTL_PVR_CREATE_VM_CONTEXT` 全部成功，GPU IRQ 447 正常递增。

### Phase 4：VIP9000 NPU 与主线 `etnaviv` 调研

- **商业兼容路径 `vipcore.ko`**：移植 VIPLite `2.0.3.5-AW` 到 Linux 7.3（`MODULE_IMPORT_NS("DMA_BUF")`、`nth_page` 宏、`void remove`、`sunxi_get_soc_dvfs() = 0x496` 匹配实机 6.6 `vf0400` 档位）。开机自动注册 `/dev/vipcore`（1008 MHz），实测：
  - `/opt/vpm_run/vpm_run -s sample.txt -l 3`：3/3 通过，平均 **`12.95 ms`**（`ret=0`）。
  - `/opt/yolov5/model/yolov5.nb`：3/3 通过，平均 **`126.4 ms`**（`cycle=127,273,414`，`ret=0`）。
- **主线 `etnaviv` 探索结论**：
  - 实机读出 VIP9000 硬件寄存器：`chipModel=0x9000`、`chipRevision=0x9202`、`chipDate=0x20230518`、`productID=0x1000003b`、`nnCoreCount=0x40211102`、`ecoID=0x05090009`。
  - Linux 7.3.6 主线 `drivers/gpu/drm/etnaviv/etnaviv_hwdb.c` 最高仅覆盖到 `model=0x8000`（VIPNano / GC8000 系列），尚未支持 `0x9000` / `0x1000003b` 硬件描述及 Mesa Teflon 后端。内核已编出 `CONFIG_DRM_ETNAVIV=m` 验证可正常加载，待上游补齐 VIP9000 支持即可切换。

### Phase 5：HDMI 2.0 桌面、双声卡 + DMA、VPU 与最终封装

1. **HDMI 2.0 + LightDM/XFCE4 桌面（`oot-drm/sunxidrm.ko`）**：
   - 将 DE352 + VO0/VO1 + TCON3/4 + HDMI 2.0 适配 Linux 7.3 DRM/hrtimer/devfreq API（`drm_atomic_state` → `drm_atomic_commit`、`fb_create` `info` 参数、`atomic_async_check` `bool` 参数、const `mode_valid`、去掉 `I2C_CLASS_DDC`、`hrtimer_init` → `hrtimer_setup`、`<governor.h>` → `<linux/devfreq-governor.h>`、`void remove`）。
   - 编译并绑定 `/dev/dri/card1`（`HDMI-A-1` + `Writeback-1` + CEC + `extcon1`）。
   - 新增 `/etc/X11/xorg.conf.d/10-sunxi-drm.conf` 解决与 `powervr` (`card0`) 抢占 PrimaryGPU 问题，`lightdm` + `Xorg :0` + `xfce4-session` 开机自动启动，`xrandr` 正常识别 `HDMI-1`。
2. **ES8389 + HDMI 双声卡与 DMA v106（`oot-sound/*.ko` + `oot-dma/sunxi-dma.ko`）**：
   - 移植 5 个音频模块并启用 `-DCONFIG_AW_DRM_HDMI20=1`（配合 `KBUILD_EXTRA_SYMBOLS` 链接 `sunxidrm` 的 `snd_hdmi_get_func`），开机自动注册 `card 0: sndi2s4 (ES8389)` 与 `card 1: allwinner-hdmi`。
   - 通过 `regulator-fixed` 常高拉起 `PB8` (`gpio40`)，使 ES8389 稳定工作在 `i2c-4` 地址 `0x10`（消除 `-ENXIO`）。
   - 将原厂 `sunxi-dma.c` 完整移植为 `sunxi-dma.ko` 替换 `sun6i-dma.ko`，实测 `speaker-test` 播放与 `arecord` 录音（188 KiB WAV）全部通过，DMA IRQ 443 (`28→51→81`) 正常递增。
3. **VPU（`oot-ve/sunxi-ve.ko`）**：
   - 移植 `cedar-ve`（`ve`/`ve1`/`ve2`），开机自动注册 `/dev/cedar_dev` 并可正常打开。
4. **最终打包与防坑修复（`afe33fef6`）**：
   - 修复 `ccu_helper_wait_for_lock` 在自旋锁内睡眠的内核级 Bug。
   - 全部 9 个 OOT 模块安装至 `/lib/modules/7.3.6-sun60i+/extra/` 并执行 `depmod -a`，生成匹配模块树的 `/boot/uInitrd-7.3.6-a733-test`，完成冷启动无报错全自动验收。

---

## 三、移植过程中踩过的核心深坑全复盘

这是整次移植最有价值的经验沉淀，几乎每个坑都是实机真刀真枪定位出来的：

### 坑 1：U-Boot 镜像架构与 28 MiB 静默踩内存红线
- **现象**：用 `mkimage -A arm64` 或未压缩内核超过 `~28 MiB` 时，U-Boot 启动直接卡死或覆盖 DTB/ramdisk 内存区（Load Addr `0x41000000`，DTB 在 `0x43000000`，间隔仅 `32 MiB`）。
- **根因**：全志板载 U-Boot 为 32 位镜像校验路径，Legacy uImage 必须使用 **`-A arm`**；且 `0x41000000` 到 `0x43000000` 空间有限。
- **解法**：始终执行 `mkimage -A arm -O linux -T kernel -C none -a 0x41000000 -e 0x41000000`，并通过精简无关驱动将 `uImage` 严格控制在 **24 MiB（`< 28 MiB`）**以内。

### 坑 2：`CONFIG_LOCALVERSION_AUTO=y` 导致模块 vermagic 漂移
- **现象**：内核源码提交一次 git commit 后重编个别模块（如 `rfkill`/`cfg80211`），加载时报 `vermagic mismatch` 拒绝加载。
- **解法**：在 `.config` 中永久固定 `CONFIG_LOCALVERSION="-sun60i"` 且 `CONFIG_LOCALVERSION_AUTO=n`，使版本号恒定为 `7.3.6-sun60i+`，后续增量修驱动/编 OOT 模块全部零摩擦匹配。

### 坑 3：`ccu_helper_wait_for_lock()` 在自旋锁中睡眠导致 `vmalloc.c:3228 BUG`
- **现象**：冷启动时 `clk_disable_unused` 报 `BUG: scheduling while atomic`，随后 `powervr` 探针 `of_clk_set_defaults()` 再次触发并紧接着在 `devm_platform_get_and_ioremap_resource()` 处触发 `kernel BUG at mm/vmalloc.c:3228` 内核崩溃。
- **根因**：`ccu_nm_enable()` 是在持有 `clk_enable_lock` 自旋锁的原子上下文中执行的，但 `drivers/clk/sunxi-ng/ccu_common.c` 的 `ccu_helper_wait_for_lock()` 调用了会 `usleep_range()` 睡眠的 `readl_relaxed_poll_timeout()`，破坏了 `preempt_count`，使后续 `ioremap` 误判处于中断上下文触发 `BUG_ON`。
- **解法**：单行改为 `readl_relaxed_poll_timeout_atomic()`（commit `afe33fef6`），所有原子调度告警与 `vmalloc BUG` 彻底消失。

### 坑 4：12 个 SDM PLL 丢失 `.common/.hw.init` 与 26 MHz 晶振基准
- **现象**：早期时钟树部分外设频率异常、MDIO 超速（> 2.5 MHz 读不到 PHY）。
- **解法**：核对 A733 实机 26 MHz 晶振（`dcxo26M` → `pll-ref` 24 MHz 换算），补全 12 个 SDM PLL 的 `.common`/`.hw.init`（`49d10648d`），并将 `gmac0` 总线时钟挂在 `200 MHz AHB` 下（`76a36d107`）。

### 坑 5：`uart1..uart8` 缺失 `reg-shift`/`reg-io-width` 引发 58 万次级联中断风暴
- **现象**：一打开 `/dev/ttyS1` 跑 `hciattach_opi`，`/proc/interrupts` 中 `ttyS1` 瞬间暴涨至 **584,720 次中断**，把 CPU 0 拖入 RCU stall，随后任何涉及 `rtnl_lock` / `synchronize_rcu()` 的操作（例如 `ip link set end0 down`）全部 D 状态死锁，连 `sshd` 与串口交互都被卡死。
- **根因**：`sun60iw2p1.dtsi` 中仅 `uart0` 配了 `reg-shift = <2>; reg-io-width = <4>;`，`uart1..uart8` 全部漏写，导致 `8250` 驱动按 8-bit 字节步长读写 32-bit 寄存器，清不掉中断标志。
- **解法**：为 `uart1..uart8` 补齐 `reg-shift = <2>; reg-io-width = <4>;`（`a286637e4`），中断次数从 58 万骤降至 6 次；同时在 `bootargs` 永久加入 `softlockup_panic=1 hung_task_panic=1 hung_task_timeout_secs=30 panic=5 oops=panic`。

### 坑 6：蓝牙 5.4 电平不匹配——3.4V `VCC-PG` 吞掉 1.8V UART 波形（最经典硬核坑！）
- **现象**：修完中断风暴后，`aicbt_init()` 已在 SDIO 成功刷入蓝牙固件（1.5 Mbps），`PG6..PG9` 引脚复用正常，环回测试通过，但发 `HCI_Reset (01 03 0c 00)` 永远只收到 1 字节 `0x00`（`TIOCGICOUNT` 显示 `brk: 1`）。
- **定位过程**：
  1. 断开 `PG6`（TX）后不再收到 `0x00`，说明确实是 AIC8800 发的回复。
  2. 写 20 行 C 程序直接轮询 `PG_DAT`（144 ns/次采样）当简易逻辑分析仪抓 `PG7`（RX）波形：发现 `HCI_Reset` 产生 `54 us` 纯低脉冲、`HCI_Version` 产生 `104.8 us` 纯低脉冲、`0xFF` 产生 `32.5 us` 纯低脉冲——恰好对应 1.5 Mbps 下 7 字节 / 15 字节 / 5 字节的帧长度，中间却没有任何高电平跳变！
  3. 排查 PMIC 寄存器发现：`AXP8191` 的 `BLDO5` (`0x2e`) 和 `CLDO1` (`0x2f`) 在原厂 6.6 上是 **`0x0d`（1.8V）**，而在 7.3.6 上被 `&sdc1` 的 `vmmc-supply = <&reg_bldo5>` 拉到了 **`0x1d`（3.4V）**！3.4V CMOS 的 `V_IH ≈ 2.4V` 高于 AIC8800 的 1.8V TX 电平，导致整个 1.5 Mbps 回复帧都无法跨过上升阈值。
- **解法**：
  - 将 `reg_bldo5` 和 `reg_cldo1` 锁定为 `1800000 uV`（`regulator-min/max-microvolt = <1800000>`）。
  - 同时发现如果 `&sdc1` 的 `vmmc-supply` 也指着 1.8V 的 `reg_bldo5`，MMC 核心会因缺少 3.3V OCR 拒绝枚举 SDIO 卡（`CMD5` 需要 3.3V OCR）；因此将 `&sdc1` 的 `vmmc-supply` 指向虚拟 3.3V `&reg_sdc0_vcc`，`vqmmc-supply` 指向真实 1.8V `&reg_cldo1`（commit `8c8fe5843`），**Wi-Fi 6 与蓝牙 5.4 完美共存**。

### 坑 7：`aic8800_btlpm` 与 `aic8800_fdrv` 的隐蔽陷阱
- **问题 A**：原厂 `aic8800_fdrv` 在禁用 OOB 唤醒时，`rwnx_register_hostwake_irq()` 返回 `-1`，导致刚创建出 `wlan0` 就把整个设备 probe 回滚失败。修复为直接 `return 0`。
- **问题 B**：原厂 `aic8800_btlpm` 初始化时会把 `bt_rst_n` 拉低脉冲一次，如果在 `aic8800_bsp` 已刷完 BT 固件之后加载，会直接把刚启动的蓝牙核复位。改为直接以 `GPIOD_OUT_LOW`（因 DTS 标了 `GPIO_ACTIVE_LOW`，物理引脚为高电平释放复位）初始化。
- **问题 C（备忘）**：原厂 `aic_bsp_driver.c` 解析 `aichw.conf` 时写了 `*(unsigned long *)((unsigned long)aicbt_info + offset) = val`，在 arm64 上会写 8 字节踩坏相邻的 `u32` 字段（例如写 `LPM_ENABLE` 会把紧挨着的 `txpwr_lvl` 清零）。如未来使用 `aichw.conf`，务必把 `TXPWR_LVL` 放最后或改成 `*(u32 *)`。
- **问题 D（冷启蓝牙附着竞态、`rfkill` 软阻塞与 `bt_wake` 唤醒脉冲）**：在 `uInitrd` 默认启动、Debian 13 (`systemd 257`) 及无连网冷启场景下，`/usr/lib/orangepi/orangepi-hardware-optimization` 需同时等待 `/proc/bluetooth/sleep/btwrite` 和 `/sys/class/net/wlan0` 后 `sleep 1`，先遍历 `/sys/class/rfkill/rfkill*` 解除 `bluetooth` 软阻塞，再在重试循环中写 `lpm=0`、对 `btwrite` 发出 `0 → 1` 上升沿唤醒脉冲（间隔 `0.2s`），并以 `hciattach_opi -n -s 1500000 /dev/ttyS1 aic 1500000 flow` 附着，方可确保无连网冷启 100% 自动拉起 `hci0 UP RUNNING`。

### 坑 8：PowerVR GPU 的真实 BVNC 不是文档常见型号
- **现象**：按常见资料配置 PowerVR 固件，驱动报 `Unknown GPU!`。
- **根因**：A733 实机 `0x01800000` 硅片读出的真实 BVNC 是 **`36.56.104.183`**（BXM-4-64 MC1）。
- **解法**：从 Imagination 官方 `linux-firmware` 的 `powervr` 分支拉取 `rogue_36.56.104.183_v1.fw`，并在内核 `pvr_device.c`/`pvr_drv.c` 加入该 BVNC 支持（`a286637e4`）。

### 坑 9：双 DRM 节点下 Xorg 选错主显卡导致 `no screens found`
- **现象**：`powervr.ko` 先加载占用了 `/dev/dri/card0`（仅渲染、无显示连接器），`sunxidrm.ko` 后加载拿到了 `/dev/dri/card1`（HDMI-A-1）。`lightdm` 拉起 Xorg 时，Xorg 默认把 `card0` 当主设备，把 `card1` 当成纯渲染副卡 `modeset(G0)`，随即报 `No devices detected / no screens found` 退出。
- **解法**：新增 `/etc/X11/xorg.conf.d/10-sunxi-drm.conf`：
  ```conf
  Section "OutputClass"
      Identifier "sunxi-drm"
      MatchDriver "sunxi-drm"
      Driver "modesetting"
      Option "PrimaryGPU" "true"
  EndSection
  ```
  按驱动名 `sunxi-drm` 匹配而非写死 `card1`，因此在 6.6（`sunxi-drm` 为 `card0`）和 7.3.6（`sunxi-drm` 为 `card1`）下均完全兼容。

### 坑 10：`sunxi-pinctrl` 3-cell GPIO 下使用 `gpio-hog` 会直接炸掉整个 `pinctrl`
- **现象**：为常高拉起 `PB8`（见坑 11）在 `&pio` 下写了 `gpio-hog`，结果启动报 `requesting hog GPIO pb8-gpio40-en (chip 2000000.pinctrl, offset 1) failed, -22`，整个 `2000000.pinctrl` 注册失败，所有依赖引脚的 eMMC / UART / I2C / GMAC 全部 defer，系统停在 `Waiting for root device`。
- **根因**：`sunxi-pinctrl` 的 `#gpio-cells = <3>`（`<bank pin flags>`），而 `gpiolib` 解析子节点 `gpio-hog` 走的是简易 2-cell 逻辑，把 `PB` (`1`) 当成不存在的 `PA1`（offset 1）导致 `-EINVAL`。
- **解法**：**永远不要在 Allwinner `&pio` 里写 `gpio-hog`**，改用标准的根节点 `regulator-fixed`（`gpio = <&pio PB 8 GPIO_ACTIVE_HIGH>; enable-active-high; regulator-boot-on; regulator-always-on;`），走标准 3-cell `of_xlate` 零风险。

### 坑 11：ES8389 I2C 地址从 `0x10` 漂移到 `0x12`
- **现象**：音频声卡注册成功，但 `es8389 4-0010` 报大量 `-ENXIO (-6)`；`i2cdetect -y 4` 显示 `0x10` 无应答，反而 `0x12` 读出芯片 ID `0x83 0x89`。
- **根因**：原厂 6.6 在 `/usr/lib/orangepi/orangepi-hardware-optimization` 中通过 sysfs 把 `gpio40`（即 `PB8`）拉高，而 Linux 7.3 默认关闭已废弃的 `CONFIG_GPIO_SYSFS`，导致 `PB8` 未被拉高，ES8389 地址切换到了 `0x12`。
- **解法**：通过 `reg_pb8_en`（`regulator-fixed`）在内核启动期拉高 `PB8`，`i2cdetect -y 4` 立即恢复为与原厂 6.6 一致的 `10: UU`，零报错。

### 坑 12：主线 `sun6i-dma` 与 A733 `dma-v106` 不兼容引发 CPU 0 死锁
- **现象**：主线 `sun6i-dma` 虽然能挂上 `4601000.dma-controller`，但一跑 `speaker-test` 或 `pulseaudio` 就触发 CPU 0 锁死与看门狗复位。
- **根因**：A733 的 `dma-v106` 与旧版 Sun6i DMA 有四处硬件差异：
  1. 中断寄存器改为每通道独立：`DMA_IRQ_EN_V102(x) = 0x134 + x*0x40`、`DMA_IRQ_STAT_V102(x) = 0x138 + x*0x40`。
  2. 多核共享控制器必须显式路由中断到 ARM64 CPU：`DMA+0x34 = 0xFF`（通道 0..7 归 ARM64）、`DMA+0x38 = 0xFF00`（通道 8..15 归 MCU）。
  3. 高位地址位域为 `SRC << 11` / `DST << 15`（字段宽度支持 32G 寻址；本板 `memory` 节点实为 4 GiB），与 A100 的 `<< 16`/`<< 18` 不同。
  4. `DMA_CHAN_PAUSE_PAUSE` 为 `BIT(0)` 而非主线的 `BIT(1)`，且 cyclic 回调处理方式不同。
- **解法**：直接将原厂验证过的 `sunxi-dma.c` 移植到 Linux 7.3（`oot-dma/sunxi-dma.ko`，仅改 `tasklet_setup` 与 `void remove`），并移除冲突的 `sun6i-dma.ko` 后执行 `depmod -a`，播录 DMA 彻底稳定。

### 坑 13：HDMI 音频 `HDMI Audio API is disable`
- **现象**：`sunxidrm.ko` 已绑定 `hdmi0`，但 `snd_soc_sunxi_codec_hdmi` 仍报 `HDMI Audio API is disable / get hdmi audio func failed`。
- **根因**：`oot-inc/video/drv_hdmi.h` 用 `#if IS_ENABLED(CONFIG_AW_DRM_HDMI20)` 包裹了 `extern int snd_hdmi_get_func(...)`，未定义该宏时会编译成返回 `-1` 的 inline stub。
- **解法**：在 `oot-sound/Makefile` 添加 `-DCONFIG_AW_DRM_HDMI20=1` 并在构建时传入 `KBUILD_EXTRA_SYMBOLS=.../oot-drm/Module.symvers`，`allwinner-hdmi` 声卡立即可用。

### 坑 14：`vipcore` 在 Linux 7.3 下的 `mmap_lock` 读锁告警（`rwsem.h:87`）与 HDMI/Regulator 残余告警清理
- **现象 A（`vipcore` 运行期 `WARNING`）**：冷启动阶段 `dmesg` 无告警，但用户态执行 `vpm_run` 映射 NPU 显存时，每次映射连续打印 3 组 `WARNING: include/linux/rwsem.h:87` 调用栈（`vipdrv_map_user` → `__vma_start_write` → `__vma_start_exclude_readers`）。
  - **根因**：`oot-vipcore/os/linux/allocator/vip_drv_mem_allocator_common.c` 的 `vipdrv_map_user()` 只持读锁 `down_read(&current_mm_mmap_sem)` 就调用了 `vm_flags_set(vma, ...)` 和 `remap_pfn_range()`；另外 `vipdrv_map_user_dma_map()` 和 `vipdrv_map_user_dma_buf()` 更是释放读锁后无锁修改 `vma` 并调用 `vm_flags_set()` / `dma_mmap_coherent()` / `dma_buf_mmap()`。在 Linux 7.3 的 per-VMA locking 下，修改 `vm_flags` 必须持有 `mmap_lock` **写锁**，否则 `rwsem_assert_held_write_nolockdep()` 触发 `WARN_ON`。
  - **解法**：将上述 3 个函数全部改为持写锁 `down_write(&current_mm_mmap_sem)` 覆盖 `find_vma`、`vm_flags_set` 与映射调用，并在所有返回路径对称 `up_write`。重编安装 `vipcore.ko` 后，实跑 `sample.txt`（12.89 ms）与 `yolov5.nb`（126.44 ms）全程 **0 WARNING**。
- **现象 B（HDMI 动态范围报错）**：桌面初始化时打印 `[drm] sunxi-hdmi: [error] hdmi drv set dynamic range 1 unsupport!`。
  - **根因**：`oot-drm/sunxi_device/hardware/lowlevel_hdmi20/dw_edid.c` 的 `dw_sink_support_sdr()` 仅在 EDID 含 HDR Static Metadata 块且 `et_n & BIT(0)` 时才返回 1，导致未插屏或普通非 HDR 显示器下 `sunxi_hdmi_get_support_hdr_mode()` 返回 0；同时 `_sunxi_drv_hdmi_hpd_plugout()` 把 `drv_dynamic_range_cap` 清零，使 Xorg 设置基础 SDR（`BIT(SHDMI_SDR) == 1`）时校验失败。
  - **解法**：在 `sunxi_hdmi_get_support_hdr_mode()` 与 `_sunxi_drv_hdmi_hpd_plugout()` 中始终保留 `BIT(SHDMI_SDR)` 作为基线能力（`drv_pixel_format_cap` 保留 `BIT(SHDMI_RGB888_8BITS)`），重编 `sunxidrm.ko` 后该错误彻底消失（注意：`sunxidrm.ko` 不可在运行期直接 `rmmod`，更新后应正常重启验证）。
- **现象 C（`dummy regulator` 提示）**：
  - `sunxi-cedar 1c10000.ve2: supply ve not found, using dummy regulator`：A733 VPU 由 `pck-600` 电源域控制而无独立 `ve-supply`，将 `oot-ve/cedar_ve.c` 的 `regulator_get(..., "ve")` 改为 `regulator_get_optional(..., "ve")` 后消除。
  - `sun60iw2-pinctrl 2000000.pinctrl: supply vcc-pk not found, using dummy regulator`：每次打开/关闭 `sndi2s4`（`PK0..PK4`）都会重复刷屏；在 `&pio` 补齐 `vcc-pk-supply = <&reg_bldo1>;`（commit `d5ec28661`，且 `sun60iw2-pinctrl` 未启用 `io_bias_cfg_variant`，不会改动电压配置）后彻底消除。
  - 其余开机早期 `t=0.99s~3.45s` 的 `vcc-pb/pc/pd/pe/pf/pg/ph/pi/pj/pl/pm` 及未接屏时的 `Goodix-TS` `AVDD28`/`VDDIO` dummy regulator 提示与原厂 BSP 行为一致，属于非致命信息提示，刻意保留以免在 `axp8191` 探针前引入早期启动依赖风险。

### 坑 15：Linux 7.3 内核 API 变化踩坑清单（移植 OOT 驱动速查）
本次移植 `aic8800`、`vipcore`、`sunxi-ve`、`oot-sound`、`sunxidrm`、`sunxi-dma` 时遇到的典型 6.6 → 7.3 API 变更汇总：

| 6.6 旧写法 | Linux 7.3 新写法 |
| :--- | :--- |
| `down_read(&mm->mmap_lock)` 后调用 `vm_flags_set` / `remap_pfn_range` | 必须持写锁 `down_write(&mm->mmap_lock)` / `mmap_write_lock(mm)`（否则触发 `rwsem.h:87` `WARN_ON`） |
| `static int xxx_remove(struct platform_device *)` | `static void xxx_remove(struct platform_device *)` |
| `MODULE_IMPORT_NS(DMA_BUF);` | `MODULE_IMPORT_NS("DMA_BUF");`（必须带引号） |
| `hrtimer_init(&t, clk, mode); t.function = fn;` | `hrtimer_setup(&t, fn, clk, mode);` |
| `tasklet_init(&t, fn, data);` | `tasklet_setup(&t, fn);` + `from_tasklet(...)` |
| `#include <governor.h>` | `#include <linux/devfreq-governor.h>` |
| `no_llseek` | `noop_llseek` |
| `drm_atomic_state`（部分场景） | `drm_atomic_commit` / `drm_atomic_commit_alloc` |
| `drm_connector_helper_funcs.mode_valid(..., struct drm_display_mode *)` | `const struct drm_display_mode *` |
| `I2C_CLASS_DDC` | 已移除，设 `adap->class = 0;` |
| `struct hdr_static_metadata`（BSP 头文件） | 与主线 `<linux/hdmi.h>`（守卫 `__LINUX_HDMI_H_`）冲突，需加条件保护 |
| `pci_msi_create_irq_domain` | `msi_create_parent_irq_domain` |
| `strncpy`（带 `-Werror=stringop-truncation`） | `strscpy` / `memcpy` |
| `of_get_named_gpio` 遗留接口 | 优先改 `devm_gpiod_get_optional`，或仅在 BSP 兼容层提供极简 `of_gpio.h` 垫片 |

### 坑 16：TF 卡槽 `&sdc0` CD 极性反转与 40 秒防抖延迟
- **现象**：将系统烧录至 TF 卡并从 TF 卡冷启时，U-Boot 可正常从 `SD/MMC 0` 加载 `7.3.6-sun60i+` 内核，但进入 Linux 后 `4020000.sdmmc`（`&sdc0`）打印 `Got CD GPIO` 并初始化后完全不枚举 TF 卡，导致 `initramfs` 卡死等待根分区。
- **根因**：
  1. 实机读取 `/sys/kernel/debug/gpio` 确认：Orange Pi 4 Pro 的 TF 卡槽检测引脚 `PF6`（`gpio-166`）**插卡为高电平（`in hi`）、拔卡为低电平（`in lo`）**；原厂 6.6 DTB 同时写了 `GPIO_ACTIVE_LOW` 与 `cd-inverted;`（负负得正 = 高电平有效），而 7.3.6 DTS 漏写 `cd-inverted` 导致主线 `sunxi-mmc` 将插卡误判为无卡。
  2. `cd-debounce-delay-ms = <40000>;` 直接沿用了 BSP 微秒值，在主线 `mmc_of_parse()` 中被解释为 **40 秒**防抖延迟。
  3. `&sdc0` 的 `vqmmc-supply` 固定在 3.3V，需移除 `sd-uhs-sdr50/ddr50/sdr104` 避免无效的 1.8V 切换尝试。
- **解法**：在 `sun60i-a733-orangepi-4-pro.dts` 的 `&sdc0` 中改为 `cd-gpios = <&pio PF 6 (GPIO_ACTIVE_HIGH | GPIO_PULL_UP)>;`、`cd-debounce-delay-ms = <200>;`、`/delete-property/ sd-uhs-*` 及 `max-frequency = <50000000>;`（`linux-allwinner-a733` commit `0d8394ca0`）。修复后 7.3.6 下 TF 卡热插拔与冷启引导均 100% 通过。

### 坑 17：升级 Linux 7.4 API 变更与主线 Pinctrl / `sun6i-dma` 去 OOT 迁移
2026-12-22 将内核从 `7.3.6` 升至 **`Linux 7.4.0-sun60i-net+`**（分支 `a733-7.4`）时，上游 `v7.4` 正式合入了首批 Allwinner A733 原生支持（`pinctrl-sun60i-a733.c`、`pinctrl-sun55i-a523-r.c` 的 `a733-r` 兼容、以及 `sun6i-dma.c` 的 `allwinner,sun60i-a733-dma` 与 `ccu_helper_wait_for_lock` 原子轮询修复），但同时也带来了一批 7.3 → 7.4 内核 API 破坏性变更：

| 7.3 旧写法 | Linux 7.4 新写法 / 处理方案 | 涉及模块 |
| :--- | :--- | :--- |
| `drm_plane_funcs.reset` / `__drm_atomic_helper_plane_reset()` | 已彻底移除，改为 `.atomic_create_state` + `__drm_atomic_helper_plane_state_init(&state->base, plane)`（注意参数顺序反转且返回 `struct drm_plane_state *`） | `oot-drm/sunxi_drm_crtc.c` |
| `drm_crtc_funcs.reset` / `__drm_atomic_helper_crtc_reset()` | 已彻底移除，改为 `.atomic_create_state` + `__drm_atomic_helper_crtc_state_init(&state->base, crtc)` | `oot-drm/sunxi_drm_crtc.c` |
| `#include <drm/drm_fb_helper.h>`、`drm_fb_helper_set_suspend_unlocked()` | 头文件已移除；改为 `<drm/drm_client_event.h>` + `drm_client_dev_{suspend,resume}(dev)`，并显式补齐 `<drm/drm_client.h>` 与 `<linux/seq_file.h>` | `oot-drm` |
| `drm_simple_encoder_init()` | 已移除，使用 `drm_encoder_init(..., &(struct drm_encoder_funcs){ .destroy = drm_encoder_cleanup }, type, NULL)` 封装 | `oot-drm/sunxi_drm_intf.h` |
| `net_device_ops.ndo_do_ioctl` | 已移除，移除/条件编译屏蔽虚拟 NMI 接口上的哑回调 | `aic8800_fdrv/rwnx_main.c` |
| `cfg80211_ops.{add,get,del}_key(..., bool pairwise, ...)` | 第 5 参数改为 `enum nl80211_key_type key_type`（`pairwise = (key_type == NL80211_KEYTYPE_PAIRWISE)`） | `aic8800_fdrv/rwnx_main.c` |
| `dma_async_device_{un,}register`（在 `<linux/dmaengine.h>` 中） | 移至内核内部 `drivers/dma/dmaengine.h`；`oot-dma/Makefile` 需将 `-I$(srctree)/drivers/dma` 置于 `-I$(src)` 之前（7.4+ 推荐直接切主线 `sun6i-dma`） | `oot-dma/Makefile` |

- **主线 Pinctrl 迁移要点**：上游 `pinctrl-sun60i-a733.c` 采用全新的 DT 驱动表机制 `pinctrl-sunxi-dt.c`（不再在 `.c` 中硬编码 2,800 行引脚表），每个 `&pio`/`&r_pio` 子节点必须声明 `allwinner,pinmux = <N>;`（混合复用组支持逐引脚数组，如 `<5 5 5 5 3>`）。经核对，上游 `a733_irq_bank_map`（`PB..PK = 0..9`）与 `a523_r`（`PL..PM = 0..1`）与板载硬件完全一致；切换至 `allwinner,sun60i-a733-pinctrl` / `allwinner,sun60i-a733-r-pinctrl` 并清理 4 个空引脚占位节点（`uart0_pins@0/1`、`uart5_pins@0/1`）后，直接删除 2,851 行自维护 pinctrl 代码，`drivers/pinctrl/` 与上游零差异且启动零告警。
- **主线 `sun6i-dma` 替代 `oot-dma`**：上游 7.4 `sun6i-dma.c` 已合入 A733 的每通道中断偏移（`0x134`/`0x138`，`stride=0x40`）与 `32G` 高地址掩码。将 DTS `&dma` 改为 `compatible = "allwinner,sun60i-a733-dma";` 并移除 `extra/sunxi-dma.ko` 后，ES8389 与 HDMI 音频连续播放全部通过且不再锁死 CPU 0，`oot-dma` 正式在 7.4+ 退役。

---

## 四、后续使用与维护注意事项

1. **安全回退机制（务必保持）**：
   - `/boot/orangepiEnv.txt` 目前仍指向原厂 `6.6.98-sun60iw2-cve98432`。平时测试 7.3.6 可通过串口在 U-Boot 中手动/脚本旁路引导：
     ```bash
     bash ./scripts/boot_736.sh
     ```
   - 任何异常只需断电重启，板子会自动回到 6.6，永不变砖。
2. **如需将 `7.3.6-sun60i+` 设为默认开机内核**：
   确认 HDMI 实屏体验及常用业务全部满意后，在板端执行：
   ```bash
   sudo cp /boot/uImage-7.3.6-a733-test /boot/uImage-7.3.6-sun60i+
   sudo cp /boot/uInitrd-7.3.6-a733-test /boot/uInitrd-7.3.6-sun60i+
   sudo mkdir -p /boot/dtb-7.3.6-sun60i+/allwinner
   sudo cp /boot/sun60i-a733-orangepi-4-pro-7.3.6.dtb /boot/dtb-7.3.6-sun60i+/allwinner/sun60i-a733-orangepi-4-pro.dtb
   sudo sed -i 's/^kernel_release=.*/kernel_release=7.3.6-sun60i+/' /boot/orangepiEnv.txt
   ```
   （若日后需切回 6.6，只需把 `/boot/orangepiEnv.txt` 改回 `kernel_release=6.6.98-sun60iw2-cve98432`。）
3. **重编内核或 OOT 模块时的注意点**：
   - 每次更新 `Image` 后，必须用 `mkimage -A arm` 打包并确认 `uImage` 小于 `28 MiB`。
   - 每次更新 DTB 后，注意同时更新 `/boot/sun60i-a733-orangepi-4-pro-7.3.6.dtb` 和 `/boot/dtb-7.3.6-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb`。
   - 每次更新 `oot-drm/sunxidrm.ko` 后，若导出符号变化，记得带着 `KBUILD_EXTRA_SYMBOLS=<REPO_ROOT>/oot/oot-drm/Module.symvers` 重编 `oot-sound` 并重新执行 `sudo depmod -a 7.3.6-sun60i+`。
   - 若执行 `update-initramfs -u -k 7.3.6-sun60i+`，必须确保 `/boot/config-7.3.6-sun60i+` 存在，并用 `mkimage -A arm -T ramdisk` 转为 `uInitrd`。
4. **GPU 用户态 Vulkan 与 NPU OpenCV 现状提醒**：
   - **PowerVR GPU**：内核主线驱动与固件已 100% 就绪；升级至 **Debian 13 (Trixie)** 并从 `trixie-backports` 安装 **Mesa `26.1.6-1~bpo13+1`** 后，已实测直接跑通 **PowerVR BXM-4-64 MC1 开源 Vulkan 1.2 + Zink OpenGL/GLES 硬件渲染**（详见 [`debian13-upgrade-guide.md`](debian13-upgrade-guide.md)）。
   - **NPU YOLOv5**：`/opt/yolov5/model/yolov5.nb` 已可通过 `vpm_run` 直接跑满硬件推理（126.4 ms）；原厂 `/opt/yolov5/yolov5` 二进制本身在 6.6 与 7.3.6 下都依赖 `libopencv_*.so.4.5`（系统装的是 4.6），如需直接跑该 Demo 二进制可自行源码重编链接系统 OpenCV 4.6。
   - **主线 `etnaviv`**：A733 NPU 为 VIP9000（`model=0x9000, pid=0x1000003b`），待 Linux 主线 `etnaviv_hwdb.c` 与 Mesa Teflon 合入 VIP9000 支持后即可无缝衔接当前已开启的 `CONFIG_DRM_ETNAVIV=m`。
5. **串口测试与看门狗注意**：
   - `boot_736.sh` 默认在 U-Boot 里开启 16 秒硬件看门狗并在 `bootargs` 里启用了 `panic=5 oops=panic softlockup_panic=1 hung_task_panic=1 hung_task_timeout_secs=30 sysrq_always_enabled=1`。但一旦 `pinctrl` 探针失败导致 `uart0` 退化为只写不读的 `earlycon`，串口 `SysRq` 无法生效，只能断电恢复——因此修改 `&pio` / `&r_pio` DTS 时务必格外小心。
