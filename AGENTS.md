# AGENTS.md — Orange Pi 4 Pro Mainline Linux & Debian Project

> 本文件面向所有在本仓库工作的 AI Agent 与开发者，沉淀了 **Orange Pi 4 Pro (Allwinner A733 / `sun60iw2`)** 持续适配最新主线 Linux 内核与最新 Debian 发行版所需的架构上下文、硬件红线、安全规范与标准流程。

---

## 1. 项目定位与仓库拓扑

本项目采用 **“主线优先 + 精准补齐 + 模块化外置（OOT）”** 架构，长期维护两套协同仓库：

| 仓库 / 目录 | 作用 | 当前基线 |
| :--- | :--- | :--- |
| **本仓库**（[`wzk4work/orangepi4pro-mainline`](https://github.com/wzk4work/orangepi4pro-mainline)） | 主集成仓：内核 `defconfig`、OOT 驱动源码（`oot/`）、构建/安装/验收脚本（`scripts/`）、宿主机串口自动化工具（`tools/serial/`）、文档（`docs/`）与项目技能（`.agents/skills/`） | `main`（支持 Linux `7.4` 主线 + 兼容 `7.3.x`） |
| **内核源码仓**（[`wzk4work/linux-allwinner-a733`](https://github.com/wzk4work/linux-allwinner-a733)） | Fork 自上游 Linux，仅叠放 A733 必需补丁以便跨版本 `git rebase` | 分支 `a733-7.4`（基于 `v7.4` 叠 28 个提交，`drivers/pinctrl/` 与 `drivers/dma/` 与上游零差异） |
| **本地敏感配置**（`.env.local`，已被 `.gitignore` 忽略） | 宿主机串口设备、板端局域网 IP、SSH 用户、`ROOT_PARTUUID`、板端构建目录、Obsidian 文档路径 | 参考 `.env.local.example` |

### 当前已验收稳定基线（2026-12）
- **内核**：`Linux 7.4.0-sun60i-net+`（`CONFIG_LOCALVERSION="-sun60i-net"`，`CONFIG_LOCALVERSION_AUTO=n`，`uImage` `22.43 MiB < 28 MiB`）
- **用户态系统**：`Debian 13.8 (Trixie)` + `XFCE 4.20` + `Mesa 26.1.6-1~bpo13+1`（`trixie-backports`）
- **已全项冷启验收且零内核告警**：8 核 big.LITTLE（A55 `1794 MHz` / A76 `2002 MHz`）、主线 `pinctrl-sun60i-a733` + `pinctrl-sun55i-a523-r`、主线 `sun6i-dma`（已去除 `oot-dma`）、TF 卡（`&sdc0`；本板为 **4 GiB / 无 eMMC** 版本）、千兆以太网（`end0`）、Wi-Fi 6（`wlan0`）、蓝牙 5.4（`hci0`）、USB 2/3.1 + PCIe RC、PowerVR BXM-4-64 主线驱动 + 开源 Vulkan 1.2 / Zink、VIP9000 NPU（`vipcore.ko`）、HDMI 2.0 + LightDM/XFCE、ES8389 + HDMI 双声卡、VPU（`sunxi-ve.ko`）、RTC、5 温区、TUN 策略路由 + `nftables`/NAT/TPROXY。

---

## 2. 不可违背的安全红线（Hard Guardrails）

任何内核升级、DTS 改动、模块构建或系统升级都**必须**严格遵守以下规则：

1. **U-Boot 镜像必须使用 32 位 Legacy 格式（`-A arm`）**
   - `uImage`：`mkimage -A arm -O linux -T kernel -C none -a 0x41000000 -e 0x41000000 ...`
   - `uInitrd`：`mkimage -A arm -O linux -T ramdisk -C none ...`
   - **禁止**使用 `-A arm64`，全志板载 U-Boot 会拒绝引导或卡死。
2. **严格遵守 `uImage < 28 MiB` 内存红线**
   - U-Boot 内核加载地址为 `0x41000000`，DTB 加载地址为 `0x43000000`（间隔仅 `32 MiB`）。
   - `uImage` 超过 `28 MiB` 会静默覆盖 DTB/ramdisk 导致启动卡死；推荐控制在 `22–24 MiB`（将非启动必需驱动编为 `=m`）。
3. **新内核必须先旁路实机验收，严禁直接覆盖默认启动**
   - 在新内核完成**串口冷启动 + `scripts/verify-board.sh` 全外设验收 + 零内核 `WARNING`/`BUG`/`Oops`** 之前，**禁止修改 `/boot/orangepiEnv.txt`**。
   - 切换默认内核前必须先备份 `/boot/orangepiEnv.txt.bak-<old>`，并保留至少一个可正常启动的回退内核。
4. **固定 `CONFIG_LOCALVERSION`，禁用 `CONFIG_LOCALVERSION_AUTO`**
   - 避免源码仓每多一次 commit 就导致 `vermagic` 漂移、OOT 模块拒绝加载。
5. **严禁在 Allwinner `&pio` 下使用 `gpio-hog`**
   - `sunxi-pinctrl` 为 `#gpio-cells = <3>`，`gpio-hog` 走 2-cell 逻辑会导致整个 `2000000.pinctrl` 探针失败，`uart0` 退化为只写 `earlycon`（SysRq 失效，只能断电恢复）。
   - 需要拉高/拉低引脚（如 ES8389 的 `PB8`）时，**一律使用根节点 `regulator-fixed`**。
6. **保持蓝牙/Wi-Fi 电平与 SDIO 兼容约定**
   - `reg_bldo5` 与 `reg_cldo1` 必须锁定 `1.8V`（`1800000 uV`），否则 `PG7`（`UART1_RX`）被拉至 3.4V 会吞掉 AIC8800 的 1.8V 蓝牙波形。
   - `&sdc1` 的 `vmmc-supply` 保持指向虚拟 3.3V `&reg_sdc0_vcc`，`vqmmc-supply` 指向真实 1.8V `&reg_cldo1`。
   - `&sdc0`（TF 卡槽）检测脚 `PF6` 插卡为高电平，必须保持 `GPIO_ACTIVE_HIGH | GPIO_PULL_UP`、`cd-debounce-delay-ms = <200>`、`max-frequency = <50000000>`。
7. **A733 DMA 驱动策略（Linux 7.4+ 主线化 / 7.3.x 兼容）**
   - **Linux 7.4+**：上游 `sun6i-dma.ko` 已原生支持 `allwinner,sun60i-a733-dma`（含每通道中断偏移 `0x134`/`0x138` 与 `32G` 高地址掩码），应保留主线 `sun6i-dma.ko` 并跳过 `oot-dma`（`scripts/build-oot.sh` 与 `scripts/install-safe.sh` 已按内核版本自动处理）。
   - **Linux 7.3.x 历史分支**：仍需使用 `oot-dma`（`sunxi-dma.ko`），并删除 `/lib/modules/<KREL>/kernel/drivers/dma/sun6i-dma.ko` 后再执行 `depmod -a`，否则 7.3 旧版 `sun6i-dma` 会在播放音频时锁死 CPU 0。
8. **OOT 模块构建顺序与运行时限制**
   - `oot-drm` 必须在 `oot-sound` 之前构建，构建 `oot-sound` 时必须传入 `KBUILD_EXTRA_SYMBOLS=<path>/oot-drm/Module.symvers` 且启用 `-DCONFIG_AW_DRM_HDMI20=1`。
   - 更新 `sunxidrm.ko` 后**不要**在运行期直接 `rmmod`，应安装后重启验证。
   - 所有自旋锁上下文中的时钟等待必须使用 `readl_relaxed_poll_timeout_atomic()`（不可睡眠）。
   - `vipcore` 内存映射修改 `vma` / `vm_flags_set()` 必须持有 `mmap_lock` **写锁**（`down_write`）。
9. **Debian 跨版本升级红线**
   - 升级前**必须**先检查并清理 `/var/log`（`orangepi-ramlog` 仅 47 MiB `zram1`，大版本升级会写入 ~16 MiB 日志）。
   - 保持 12 个原厂 BSP/固件/回退内核包处于 `apt-mark hold`（但**不要** hold `orangepi-config` 与 `orangepi-*-desktop-xfce`）。
   - 升级必须在板端 `tmux` 中执行“先 `apt-get -d` 预下载 → 两阶段升级”，重启前逐项核对 `/boot/`、OOT 模块、固件和 `sshd -t`。
10. **隐私与发布安全**
    - **禁止**将个人局域网 IP、Wi-Fi SSID/密码、SSH 密钥、`/dev/cu.usbmodem*` 串口号等机器私有信息写入受 Git 追踪的文件；统一放入 `.env.local`（已 gitignore）。
    - **禁止**在未经用户明确要求的情况下执行 `git push` 或发布 GitHub Release。

---

## 3. 硬件与驱动关键速查

完整寄存器、电源轨与引脚表见 [docs/hardware-reference.md](docs/hardware-reference.md)。最常用的核心事实：

- **SoC**：Allwinner A733（`sun60iw2`），6× Cortex-A55 + 2× Cortex-A76，**4 GiB** LPDDR5（主线实测 `memory@40000000` 的 `reg = <0x0 0x40000000 0x0 0x100000000>`，`MemTotal = 3941052 kB`），26 MHz 晶振（`dcxo26M`）
- **本板无 eMMC（已确认为 4 GiB / 无 eMMC 硬件版本）**：原厂 DT 的 `mmc2` = `4022000.sdmmc`（`non-removable`、8-bit、带 `vmmc`/`vqmmc`）在本主线内核下仍会 `okay` 并 `initialized`，但**没有任何卡绑定**（`/sys/bus/mmc/devices` 只有 Wi-Fi 与 TF 卡），这与板上根本没焊 eMMC 一致；第二路候选 `4023000.sdmmc` 在 DT 中为 `disabled`。写文档/脚本时一律以实机 `lsblk` 为准，**不要假定存在 eMMC**（早期文档里的 `468 GiB eMMC` 仅指 PCIe NVMe，不是板载存储）。
- **PMIC**：AXP8191（39 路稳压，`BLDO5/CLDO1 = 1.8V`，`BLDO1/2/5` 供以太网/音频）
- **PowerVR GPU**：主线 `drivers/gpu/drm/imagination`（`powervr.ko`），真实硅片 **BVNC = `36.56.104.183`**（BXM-4-64 MC1），官方开源固件 `rogue_36.56.104.183_v1.fw`（`/lib/firmware/powervr/`）；双 DRM 下通过 `configs/xorg/10-sunxi-drm.conf` 指定 `sunxi-drm` 为 Xorg `PrimaryGPU`
- **VIP9000 NPU**：`oot/oot-vipcore`（`vipcore.ko`，VIPLite `2.0.3.5-AW`）；硬件 ID：`chipModel=0x9000`、`chipRevision=0x9202`、`productID=0x1000003b`（内核已预留 `CONFIG_DRM_ETNAVIV=m` 持续跟踪主线支持进展）
- **VIP9000 用户态**：光有 `/dev/vipcore` 跑不了模型，还需闭源 VIPLite **2.0** 运行时 `libNBGlinker.so` + `libVIPhal.so`（**不要**去找 v1.13 那一支的 `libVIPlite.so`/`libVIPuser.so`，那是 VIP-Nano）。`scripts/fetch-npu-userspace.sh` 按 commit + SHA256 取回并交叉编译 `vpm_run`；Arch 镜像默认内置（`WITH_NPU=0` 关闭 —— 专有二进制，对外发布前请关）。NBG 的 `Target:` 必须是 `0x1000003b`（可用同仓 `tools/nbinfo` 在 x86 宿主机检查）；把 ONNX/Caffe/TF 编成 NBG 的 ACUITY Toolkit 由全志自家渠道分发，本仓库不镜像，所以当前只能跑现成模型。
- **ES8389 声卡**：由根节点 `reg_pb8_en` 拉高 `PB8`（`gpio40`），固定位于 `i2c-4` 地址 `0x10`
- **无线**：AIC8800D80（树内 `aic8800_{bsp,fdrv,btlpm}`），`ttyS1` 1.5 Mbps + `flow` 硬件流控；蓝牙冷启需解除 `rfkill` 软阻塞并执行 `lpm=0` + `btwrite` `0 → 1` 上升沿唤醒脉冲

---

## 4. 目录结构与工具地图

```text
.
├── AGENTS.md                        # 本文件：Agent 入口规范与安全红线
├── .agents/skills/                  # 按需加载的项目专属工作流技能
│   ├── kernel-upgrade/SKILL.md      # 升级主线/稳定版内核全流程 SOP
│   ├── debian-upgrade/SKILL.md      # 升级 Debian 发行版与 Mesa 图形栈 SOP
│   ├── image-release/SKILL.md       # 打包脱敏社区镜像与发布 Release SOP
│   └── arch-port/SKILL.md           # Arch Linux ARM 适配与免板端镜像构建 SOP
├── .env.local.example               # 机器私有配置模板（复制为 .env.local 使用）
├── boot/
│   └── vendor/                        # 原厂 U-Boot 引导脚本（boot.cmd / boot.scr）与出处说明
├── configs/
│   ├── orangepi4pro_defconfig       # 可复现内核配置（含策略路由/nftables/NAT/TPROXY）
│   └── xorg/10-sunxi-drm.conf       # 双 DRM PrimaryGPU 配置
├── overlay/
│   └── arch/                          # Arch Linux ARM 专属覆盖层（AIC8800 蓝牙 attach + unit）
├── oot/                             # 6 组 OOT 驱动源码（oot-{inc,dma,drm,sound,ve,vipcore}）
├── scripts/
│   ├── check-upstream.sh            # 查询 kernel.org 最新版本并与当前基线对比
│   ├── build-kernel.sh              # 编译 Image、32 位 uImage (<28 MiB)、DTB、树内模块
│   ├── build-oot.sh                 # 按依赖顺序编译全部 OOT 模块
│   ├── fetch-firmware.sh            # 拉取并校验官方 PowerVR 固件
│   ├── fetch-npu-userspace.sh       # 拉取并校验 VIP9000 闭源用户态（VIPLite 2.0）+ 现编 vpm_run
│   ├── install-safe.sh              # 旁路安全安装（Debian/Ubuntu，绝不改动 orangepiEnv.txt）
│   ├── install-safe-arch.sh         # 旁路安全安装（Arch：mkinitcpio + uInitrd，同样不动 env）
│   ├── build-image-arch.sh          # 免板端、免 loop 挂载组装 Arch Linux ARM 可烧录镜像
│   └── verify-board.sh              # 板端冷启后全外设自动验收脚本（包管理检查按发行版分派）
├── tools/serial/                    # Mac/Linux 宿主机串口守护与自动旁路测试工具
│   ├── serial_daemon.py             # 串口驻留守护进程（日志 + FIFO + autobreak + SysRq）
│   ├── sercmd.py                    # 通过 FIFO 发送命令并按正则等待输出
│   ├── boot_test.sh                 # 通用 U-Boot 旁路引导测试脚本（支持 16s 硬件看门狗）
│   └── README.md
├── tools/mkimage-legacy.py          # 纯 Python Legacy uImage/uInitrd 封装器（宿主机无 mkimage 时）
├── tools/inimgscan.py               # 在裸镜像内直接定位并校验 Legacy 头（烧卡前最后一道）
├── tools/imgcheck.py                # 对已解包的 uImage/uInitrd 做同样的 Legacy 头校验
├── tools/extract-vendor-payload.sh  # 从原厂 u-boot_partition_fix.sh 提取引导 blob / ref_boot.scr
└── docs/
    ├── hardware-reference.md        # 硬件地址、寄存器、PMIC 电源轨与引脚速查表
    ├── roadmap.md                   # 当前状态与后续主线内核 / Debian 适配路线图
    ├── porting-guide.md             # Linux 7.3.6 移植复盘与 16 大避坑指南（脱敏公开版）
    ├── debian13-upgrade-guide.md    # Debian 13 + Mesa 26.1.6 PowerVR 升级与镜像指南
    └── archlinux-port-guide.md      # Arch Linux ARM 适配：引导契约、镜像构建与未验收项
```

---

## 5. 常用任务启动方式

- **检查上游内核最新动态**：运行 `./scripts/check-upstream.sh`
- **准备升级到新主线/稳定内核（如 `7.3.8` / `7.4`）**：激活技能 `.agents/skills/kernel-upgrade/SKILL.md`
- **准备升级 Debian 或 Mesa 图形栈（如 `13.x` / `14 Forky`）**：激活技能 `.agents/skills/debian-upgrade/SKILL.md`
- **准备打包可烧录 `.img.xz` 镜像或发版**：激活技能 `.agents/skills/image-release/SKILL.md`
- **构建 / 维护 Arch Linux ARM 镜像**：激活技能 `.agents/skills/arch-port/SKILL.md`（详见 `docs/archlinux-port-guide.md`）
- **串口自动旁路测试新内核**：先在 `.env.local` 配好串口与 `ROOT_PARTUUID`，参考 `tools/serial/README.md` 启动 `serial_daemon.py` 并运行 `tools/serial/boot_test.sh`
- **板端运行全外设验收**：在开发板上执行 `./scripts/verify-board.sh`
