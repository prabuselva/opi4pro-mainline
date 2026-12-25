# Arch Linux ARM 适配指南（Orange Pi 4 Pro / Allwinner A733）

> 分支：`archlinux_support`。本文记录把本仓库的内核产物装进 **Arch Linux ARM** 的完整方法、必须遵守的引导契约、以及**尚未在硬件上验收**的部分。
> Debian 主线的红线与流程不变，见 `AGENTS.md`；本文只写 Arch 增量。

---

## 1. 当前范围

| 项目 | 状态 |
| :--- | :--- |
| `scripts/build-image-arch.sh` 免板端组装可烧录 `.img` | 已实现并跑通**两种模式**：vendor 6.18 产物、主线 7.4 交叉编译产物 |
| 引导链产物（`boot.scr` / `uImage` / `uInitrd` / `dtb/`）落位 | 已实现，已用 `debugfs` 逐项校验 |
| `scripts/install-safe-arch.sh` 旁路安装（`mkinitcpio` + `uInitrd`） | 已实现，**未上板运行** |
| `overlay/arch/` AIC8800 蓝牙冷启 attach + systemd unit | 已实现（序列与 `docs/debian13-upgrade-guide.md` 第三节一致），**未上板运行** |
| `scripts/verify-board.sh` 包管理检查按发行版分派 | 已实现（`dpkg --audit` / `pacman -Dk` + `pacman -Qkk`） |
| `scripts/fetch-npu-userspace.sh` VIP9000 用户态（commit + SHA256 锁定） | 已实现并**默认打进镜像**（`WITH_NPU=0` 可关），产物已逐字节核对 |
| `tools/mkimage-legacy.py`（宿主机无 `mkimage` 时的替代） | 已实现，对原厂 `uImage`/`uInitrd` 逐字节复现 |
| **冷启动验收** | **未做**（`AGENTS.md` 红线 1/3 仍然欠着）：需在配好 `.env.local` 的开发机上用 `tools/serial/` 跑 |
| **主线 Linux 7.4 + OOT 模块的 Arch 镜像** | **已构建**：`out/Orangepi4pro_ArchLinux_aarch64_7.4.0.img`（`7.4.0-sun60i-net+`，8 个 OOT `.ko`，`oot-dma` 按红线 7 自动跳过），仅欠冷启验收 |

Arch 层的取舍原则：**构建层保持发行版中立**（`build-kernel.sh` / `build-oot.sh` 一行未改），Debian 假设只出现在 install / verify 层，Arch 走并列的新文件而不是改写 Debian 路径。

---

## 2. 引导契约（权威出处）

不要凭印象猜，这套板子的引导契约写死在全志原厂 U-Boot 里，出处是 BSP 仓的 `scripts/u-boot_partition_fix.sh`（原厂自带的"卡引导坏了"修复工具，内嵌 base64 + tar.gz payload）：

```text
0 .. 32 MiB          boot0 + TF-A + SCP + U-Boot 合并 blob
                     原厂写法：dd bs=512 seek=16  （等价 bs=8k seek=1）
                     blob 大小 18178048 字节
MBR(dos)             单分区，起始扇区 65536（32 MiB），id 83
/boot/boot.scr       依次 load：uInitrd → uImage → dtb/${fdtfile}
                     （fallback：${fdtfile}，再 fallback：
                       dtb/allwinner/sun60i-a733-orangepi-4-pro.dtb）
                     最后 bootm kernel ramdisk fdt
/boot/orangepiEnv.txt 由 env import -t 导入，**不能写注释行**
                     键：verbosity bootlogo console earlycon overlay_prefix
                         fdtfile rootdev rootfstype extraargs overlays
                         user_overlays docker_optimizations
```

三个容易踩的点：

1. **env 文件查找顺序**是 `bananapiEnv.txt → radxaEnv.txt → orangepiEnv.txt → a733-allwinnerEnv.txt`。本镜像只写 `orangepiEnv.txt`，命中第 3 项；如果哪天你在 `/boot` 放了前两个名字的文件，你的配置会被静默忽略。
2. **`uImage` 容器必须是 32 位 `-A arm`**（`AGENTS.md` 红线 1），哪怕内核是 aarch64；而 `boot.scr` 的容器是 `-A arm64 -T script`。两者不是一回事。
3. **`root=` 只能写 `/dev/...` 或 `PARTUUID=`**：不带 initramfs 时内核不认 `root=UUID=`。镜像**故意不输出 `rootdev=`**，让 `boot.cmd` 用 `part uuid` 取到 U-Boot 实际引导那块设备的 `PARTUUID=`（原因见第 5 节：主线把 TF 卡槽枚举成 `mmcblk2`，原厂编号对不上，而且 MBR disk ID 每次构建都不同）；`/etc/fstab` 里再按 FS UUID 挂载。

`boot/vendor/` 下存了 `boot.cmd` + `boot.scr` 及出处说明（从原厂镜像 `debugfs` 只读导出，与 payload 里的 `ref_boot.cmd` 校验和一致，仅 mkimage 时间戳不同）。**不要手改 `boot.scr`**。

---

## 3. 一条命令出镜像

### 3.1 vendor 内核模式（当前可用，宿主机要求最低）

不需要交叉编译器，不需要 sudo，不需要板子：

```bash
A=~/projects/opi4-pro/artifacts
PREBUILT_DIR=$A/vendor-kernel \
VENDOR_FIX_SCRIPT=../Allwinner-A733-kernel/scripts/u-boot_partition_fix.sh \
ARCH_ROOTFS=$A/alarm-aarch64.tar.gz \
ARCH_ROOTFS_SHA256=42a4eeaa038994ffd31fa173256ef2f0ef511358eeb41b9ea1f8626391b9b319 \
FW_DIR=$A/vendor-firmware \
HCIATTACH_OPI=$A/vendor-kernel/hciattach_opi \
IMG_SIZE=3800M \
    scripts/build-image-arch.sh
```

宿主机只需要：`tar`、`e2fsprogs`（`mkfs.ext4`/`debugfs`）、`util-linux`（`sfdisk`/`fdisk`）、`cpio`、`openssl`、`curl`、`python3`。没有 `mkimage` 时脚本自动改用 `tools/mkimage-legacy.py`。

非 root 时脚本会自我 re-exec 进 user namespace。注意 `unshare -r` **只映射 uid 0**，解不开 Arch tarball 里 uid 1000（`alarm`）和一堆系统属主的文件；脚本因此优先申请调用者的 `/etc/subuid`/`/etc/subgid` 区间（内核 ≥ 6.3 允许映射自己拥有的区间，不需要 setuid helper），探测失败才退回 `-r` 并告警。

### 3.2 主线模式（宿主机交叉编译，已跑通）

`oot/` 六组驱动源码就在本仓库里（无需任何 token），内核树用 `AGENTS.md` 第 1 节的 fork：

```bash
# 宿主机依赖：aarch64-linux-gnu-gcc、bc（Arch: pacman -S aarch64-linux-gnu-gcc bc）
# 无 mkimage 时两个脚本都会自动改用 tools/mkimage-legacy.py（可用 PATH 里的 shim）
cd ~/projects/opi4-pro/orangepi4pro-mainline
export PATH=$PWD/out/bin:$PATH          # 可选：mkimage → tools/mkimage-legacy.py 的 shim

KERNEL_SRC=../linux-allwinner-a733 CROSS_COMPILE=aarch64-linux-gnu- \
    ./scripts/build-kernel.sh           # 产出 out/uImage-<KVER>-a733-test、*.dtb、config-*、modules/<KREL>
KERNEL_SRC=../linux-allwinner-a733 CROSS_COMPILE=aarch64-linux-gnu- \
    ./scripts/build-oot.sh              # 产出 out/extra/*.ko（7.4+ 自动跳过 oot-dma）

# 然后按 3.1 的命令再跑一次，只是不要传 PREBUILT_DIR，并加 CROSS_COMPILE：
#   CROSS_COMPILE=aarch64-linux-gnu- 必须传，否则 modules_install 会用宿主机 strip
#   去剥 aarch64 .ko，报 "Unable to change the format of this file"
```

`build-image-arch.sh` 会照旧执行 DMA 二选一策略（`AGENTS.md` 红线 7）：KVER ≥ 7.4 时保留树内 `sun6i-dma.ko`，只有 7.3.x 才装 `sunxi-dma.ko` 并删掉主线模块。

### 3.3 常用开关

| 变量 | 默认 | 说明 |
| :--- | :--- | :--- |
| `PREBUILT_DIR` | 空 | 自动发现 `uImage` / `*.dtb` / `config-*` / `modules/<KREL>` / `initrd.img-*` |
| `CROSS_COMPILE` | 空 | 主线模式下传给 `modules_install` 的 strip 前缀；在 x86_64 上交叉编译出的内核树**必须**传（如 `aarch64-linux-gnu-`） |
| `VENDOR_FIX_SCRIPT` | 空 | 从其内嵌 payload 取 `BOOTLOADER` 与 `BOOT_SCR` |
| `ARCH_ROOTFS_SHA256` | 空 | **不填就是不校验**，脚本会 WARN |
| `ENABLE_SSHD` | `1` | Arch 基础包**自带 sshd 开机自启**，本镜像保持打开；tarball 里**没有任何 host key**，首启由 `sshdgenkeys.service`（`sshd.service` 的 `Wants=`）跑 `ssh-keygen -A` 现场生成，所以开机自启不泄露密钥 |
| `PKGET_HOLD` | `linux-aarch64* linux-firmware*` | 写进 `/etc/pacman.conf` **`[options]` 段**的 `IgnorePkg`，阻止 `-Syu` 覆盖本板自持的 `/boot` 与 `/usr/lib/firmware`（支持 shell 通配符） |
| `IMAGE_HOSTNAME` | `opi4pro-arch` | 故意不叫 `HOSTNAME`：bash 会把编译机的主机名塞进这个变量 |
| `EXTRAARGS` | `cma=256M cpuidle.off=1` | 见第 5 节 |
| `WANT_INITRD` | `0` | 仅在 aarch64 宿主机上才会调 `mkinitcpio` |
| `WITH_NPU` | `1` | `0` 则不抓、不装 VIP9000 专有用户态（**对外发布镜像前请设 0**，见第 7 节） |
| `NPU_DIR` | 空 | 已准备好的 VIPLite 2.0 目录；为空时脚本自己调 `fetch-npu-userspace.sh` |

---

## 4. 产物来源与校验

- **Arch 根文件系统**：`ArchLinuxARM-aarch64-latest.tar.gz`（829367415 字节，`sha256 42a4eeaa…b9b319`）。
  上游 `os.archlinuxarm.org` 的证书不覆盖 `os.` 主机名，直连 TLS 会失败；脚本候选列表里优先官方镜像站（TUNA 等），并且**总是打印 sha256**，建议显式传 `ARCH_ROOTFS_SHA256`。同时校验过上游 `.md5` 与 `.sig`。
- **引导 blob / `ref_boot.scr` / 原厂 DTB**：`tools/extract-vendor-payload.sh <u-boot_partition_fix.sh> <dest>`，三步（`tail` 掉 marker 之前内容 → `base64 -d` → `tar -xz`）与原厂脚本自己在卡上做的完全一致。已验证提取出的 `bootloader-orangepi-4-pro.bin` 与既有 bundle 逐字节相同。
  ⚠️ 该脚本**不在** Debian 1.3.0 镜像的 `/usr/sbin` 里，只在全志 BSP 仓或已运行的板子上，别照着"从镜像 dump"去找。
- **`hciattach_opi` 与 AIC8800 固件**：从原厂 Debian 镜像**只读**导出：

  ```bash
  debugfs -R "dump /usr/bin/hciattach_opi"      <partition-image>
  debugfs -R "rdump /usr/lib/firmware/aic8800"  <partition-image>
  ```

  整盘 `dd` 出分区镜像同样不需要 root（`debugfs` 只读打开文件镜像）。
- **主线 7.4 内核产物**：`scripts/build-kernel.sh` + `scripts/build-oot.sh` 在 x86_64 Arch 宿主机上交叉编译（GCC 16.1.0 / binutils 2.47，非 Debian 基线的 14.2.0；需要严格 parity 就按 `AGENTS.md` 在板端编译后走 `PREBUILT_DIR`）。`uImage` 23652928 字节 = 22 MiB < 28 MiB，头/数据 CRC 均 OK。
- **PowerVR 固件**：Arch 官方 `linux-firmware` **不含**本板 BVNC，`FW_DIR` 里要放 `scripts/fetch-firmware.sh` 取来的 `powervr/rogue_36.56.104.183_v1.fw`，与 AIC8800 固件合并成一个目录一起传入。
- **VIP9000 用户态**：`https://github.com/ZIFENG278/ai-sdk` @ `fc90006d0f6569da2f6726c2d8395877686f5aca`，逐文件 SHA256：

  ```text
  bc7be2d3d09433af0c58737864e6ece3efe08ba8fa265d44f1080decc4d26e82  libNBGlinker.so
  b2e534c9eed89f814aa9825b29d9d078392b420d4cf520bb10e7771ed448e6ea  libVIPhal.so
  ```

  两者都是 `ELF 64-bit AArch64`，SONAME 无版本号，最高只引用 `GLIBC_2.29`。已验证从成品镜像里 `debugfs dump` 出来的 `libNBGlinker.so` 与上面的哈希逐字节一致。
- **vendor 内核产物**：`uImage`（27744832 字节，`26 MiB < 28 MiB`）、`initrd.img-6.18.62-sun60iw2`、`config-*`、DTB、整棵 `modules/<KREL>`，同样由 `debugfs rdump` 导出。

---

## 5. 必须知道的坑

**深睡挂死。** 热频调节（thermal cpufreq 触发 `handle_update`）与深度 idle（PSCI `CPU_SUSPEND`，由 SCP 固件处理）竞争，曾在以太网负载 11–14 分钟后让内核在 idle task 上 `Oops - Undefined instruction` 冻死。原厂参考 `orangepiEnv.txt` 就带 `cpuidle.off=1`，本镜像默认照抄。要恢复 idle，必须同时具备主动散热（压住 60 °C passive trip）与 AXP8191 电压步进修复；折中做法是只关 state1/2 保留 WFI。

**`IgnorePkg` 与 `/boot`、`/usr/lib/firmware` 归属。** Arch 基础镜像自带 `linux-aarch64` 家族（内核、headers、docs、tools），它们的 `/boot/Image`、`initramfs-linux.img`、`dtbs/` 对本板毫无用处；Arch 的 `linux-firmware*` 又正好拥有 `/usr/lib/firmware` —— 也就是 PowerVR `powervr/rogue_36.56.104.183_v1.fw` 与 AIC8800D80 Wi-Fi/BT blob 的落地目录。一次 `-Syu` 就可能覆盖 `/boot`，或让新 `linux-firmware` 与这些**不受 pacman 记录**的文件相冲突。脚本写入（默认值见 `PKGET_HOLD`，通配符可同时按住整个内核家族）：

```text
IgnorePkg = linux-aarch64* linux-firmware*
```

**这条指令必须落在 `[options]` 段里。** 基础 `/etc/pacman.conf` 的最后一段是 `[aur]`，早期版本用 `>>` 追加到文件末尾，pacman 于是报 `config file /etc/pacman.conf, line 94: directive 'IgnorePkg' in section 'aur' not recognized`，`-Syu` 直接失败；更糟的是，在只把警告当作噪音的环境里，`/boot` 的保护会**静默失效**。现在脚本用 `awk` 插到 `^\[options\]` 之后，并加了两道硬校验：没有 `[options]` 就报错退出，插完之后再用 awk 复查该指令所在段名，不是 `[options]` 同样报错退出。幂等的判据也必须盯指令本身（`^[[:space:]]*IgnorePkg[[:space:]]*=`）而不是注释标记 —— 标记文本是 `orangepi4pro-mainline`，里面**不含** `opi4pro` 这个子串，早先 `grep -q 'opi4pro'` 因此永不命中、每跑一次就多插一行。

这些包与文件**保留不删**（删了会让 `pacman -Qkk` 报缺失，而 `verify-board.sh` 要用它的结果）；本板走 `boot.scr → uImage + uInitrd + dtb/${fdtfile}`，那堆文件是死文件。代价是别的设备的固件升级也一并被按住 —— 本板的 Wi-Fi/BT/GPU 固件都不来自 `linux-firmware`，所以这笔交换是划算的，需要时用 `PKGET_HOLD="..."` 重建或在板上删掉该行。

**内核缺 Landlock 会让 pacman 7 的沙箱起不来。** pacman 7 默认在 `--sysupgrade` 时用 Landlock 包住脚本执行，而 `CONFIG_SECURITY_LANDLOCK` 在 `security/landlock/Kconfig` 里**没有 `default y`**（只 `depends on SECURITY`），我们的 defconfig 没写它就被静默编掉，于是 `pacman -Syu` 报：

```text
restricting filesystem access failed because Landlock is not supported by the kernel!
switching to sandbox user 'alpm' failed!
```

根因修法是在 `configs/orangepi4pro_defconfig` 里加 `CONFIG_SECURITY_LANDLOCK=y`（`CONFIG_LSM` 的默认串本来就含 `landlock`，无需另外显式写）；临时绕行可用 pacman 官方文档给出的 `DisableSandboxFilesystem`（或命令行 `--disable-sandbox`）。教训：**内核配置里没有 `default y` 的安全模块必须显式打开，否则用户态会按“内核支持”的假设静默降级。**

**并列安装不变。** 内核升级仍按 `AGENTS.md` 红线 3：`install-safe-arch.sh` 装**带 tag 的并列产物**，验收通过前**不碰 `/boot/orangepiEnv.txt`**。这也是当前不给 `PKGBUILD` + pacman hook 的原因——hook 会在升级瞬间自动改写引导路径，正好是红线禁止的动作。

**Legacy 头必须 `ih_os=5` / `ih_arch=2`。** 宿主机上没有 `mkimage` 时构建会回退到 `tools/mkimage-legacy.py`，它的 `linux` 枚举一度被写成 `9`。这样的 `uImage` 在板上会把三个文件全读进内存、打印 `Image Type:  ARM Unknown OS Kernel Image`，然后 `ERROR: booting os 'Unknown OS' (9) is not supported` 死掉——中途那句 `kernel addr 0x41000000 ... exceed kernel scope` 只是全志 U-Boot 的提示，**不是**致命原因。现在 `build-kernel.sh` 与 `build-image-arch.sh` 都优先用真 `mkimage`，回退后也断言 `ih_os`/`ih_arch`/`ih_type` 与 `ih_hcrc`，把这类错误挡在宿主机而不是板上。两条配套实测经验：U-Boot 的 `mw.l` 按**小端**写入，而 Legacy 头字段是大端，内存里改 `ih_hcrc` 只能用 `mw.b` 逐字节写；手工 `bootm` 之前必须 `fdt addr` + `fdt resize`，否则 `/chosen` 建不出来，直接 `FDT creation failed! hanging...` 只能断电。

**别把 `root=` 写死成 `/dev/mmcblk0p1`。** 原厂 BSP 管 TF 卡槽叫 `sdc0`，主线不认这个编号：`7.4.0-sun60i-net+` 实测 TF 卡枚举成 **`mmcblk2`**，而 DTB 里的 `sunxi-mmcN` 别名主线 `sunxi-mmc.c` 根本不读（不调 `of_alias_get_id()`），索引只按 probe 顺序来，跨内核/跨设备都不稳定。所以镜像的 `orangepiEnv.txt` **不再输出 `rootdev=`**，让 `boot.cmd:52/54` 用 `part uuid` 取到的、U-Boot 实际引导的那块设备的 `PARTUUID=`；内核自己就能解析 `PARTUUID=`（`block/early-lookup.c`，`CONFIG_MSDOS_PARTITION=y`），不需要 initramfs。写死 `mmcblk0p1` 的症状是内核卡在 `Waiting for root device /dev/mmcblk0p1...`。实机核对：`findmnt -no SOURCE /` 给出 `/dev/mmcblk2p1`，`dmesg` 里 `mmcblk2: mmc2:aaaa SL16G 14.8 GiB`。

**`hciattach -n` 不能配 `Type=oneshot`。** `aic8800-bt.service` 最早写的是 `Type=oneshot` + `RemainAfterExit=yes`，但 `aic8800-bt-attach` 最后一行是 `hciattach_opi -n ...`——`-n` 就是**不后台化**，于是 `ExecStart` 永不返回、oneshot 的 job 永不结束，`multi-user.target` 无限 `waiting`，`systemctl is-system-running` 永远停在 `starting`；又因为 `Before=bluetooth.service`，上层服务也开不起来。现在改成 `Type=simple` + `Restart=on-failure`（前台进程交给 systemd 监督，停服务时 `hci0` 随 cgroup 一起消失）。改完实机 `systemctl list-jobs` 为空、`is-system-running` 为 `running`。

**验收脚本的判据不要依赖可选工具包。** `verify-board.sh` 开头是 `set -euo pipefail`，原来的 `USB_BUSES="$(lsusb ... | wc -l || echo 0)"` 在没装 `usbutils` 的 Arch 上会同时拿到 `wc` 的 `0` 和 `|| echo 0` 的 `0`（pipefail 把 127 当成管道失败），`[` 于是报 `integer expected` 并把 6 个 USB 控制器误报成 0。现在直接数 `/sys/bus/usb/devices/usb*`，蓝牙检查也区分“没装 BlueZ”与“控制器没 attach 上”。教训：**板端验收脚本的判据优先取 sysfs，不要拿包管理器里可能没有的命令当充要条件。**

---

## 6. 蓝牙

`overlay/arch/usr/lib/systemd/system/aic8800-bt.service`（`Before=bluetooth.service`）调用 `overlay/arch/usr/local/bin/aic8800-bt-attach`，序列与 Debian 侧冷启验收结论一致：等 `/proc/bluetooth/sleep/btwrite` 与 `/sys/class/net/wlan0` → 解蓝牙 rfkill 软阻塞 → `lpm=0` → `btwrite` 写 `0`，`sleep 0.2`，再写 `1` 制造上升沿 → `hciattach_opi -n -s 1500000 /dev/ttyS1 aic 1500000 flow`。

上游 BlueZ 的 `hciattach` **没有 `aic` 协议**，所以缺 `hciattach_opi` 时脚本直接失败并给出取用说明，不做"降级尝试"。

**实机现状（`7.4.0-sun60i-net+` + Arch）**：attach 本身成功——journal 走到 `AIC Bluetooth: Done setting line discpline`，`/sys/class/bluetooth/hci0` 出现且挂在 `2501000.uart:0/…/tty/ttyS1/hci0`，内核也登记了 `hci0` 的 rfkill。**但 Arch 最小镜像里没有 BlueZ**，而内核要到设备被拉起（`HCI_INIT` 走完、读到 BD_ADDR）才导出 `hci0/address`，所以 `hci0` 停在 DOWN、rfkill 显示 `Soft blocked: yes`。换句话说：**内核侧链路已验收通过，缺的只是用户态**。要在 Arch 上做到 Debian 那样的 `UP RUNNING`，得装 `bluez`（`btmgmt power on` 或 `hciconfig hci0 up`）；`verify-board.sh` 现在会把这一情况报成 `attached via hciattach; not raised - BlueZ (hciconfig) not installed`，不再把"没用户态"误报成"控制器坏了"。

---

## 7. NPU（VIP9000）

`oot-vipcore` 只给到内核侧的 `/dev/vipcore`。要真的跑一个网络，还缺 VeriSilicon/全志闭源的 VIPLite 2.x 用户态：

| 镜像内路径 | 作用 |
| :--- | :--- |
| `/usr/lib/libNBGlinker.so` | 加载编译好的 NBG 网络并驱动 NPU |
| `/usr/lib/libVIPhal.so` | 直接对 `/dev/vipcore` 下 ioctl 的 HAL |
| `/usr/local/bin/vpm_run` | 命令行跑 `.nb` / `.nbg` 的示例程序 |

`scripts/fetch-npu-userspace.sh` 就是把这三样取回来：按 commit 锁定 `ZIFENG278/ai-sdk`（Radxa 给 A733 板子的 NPU 文档用的就是这份 AI SDK 镜像），逐文件 SHA256 校验，再用 `aarch64-linux-gnu-gcc` **现编** `vpm_run`——头文件 `vip_lite.h` 在同一棵树里，所以 runner 是可复现构建出来的，不是从某个镜像里抠出来的二进制。

两个最容易搞错的点：

1. **别去找 `libVIPlite.so` / `libVIPuser.so`**：那是 v1.13 API（VIP-Nano 那一支，`examples/vpm_run/makefile.linux` 里写的 `-lVIPlite -lVIPuser` 就是它）。VIP9000 用 v2.0，运行时只有 `libNBGlinker.so` + `libVIPhal.so` 两个文件，缺一不可。
2. **变体取 `glibc-gcc13_2_0`**：树里还有 `glibc-gcc10_2_0` / `glibc-gcc11_3_0` / `aarch64-none-linux-gnu`。gcc13 这份最高只引用 `GLIBC_2.29`，Debian 13 和 Arch 都能直接加载；反过来（拿 Arch 的新 glibc 编出来丢到旧系统）才会炸。

`build-image-arch.sh` 默认 `WITH_NPU=1`：构建时自动调用该脚本（`CROSS_COMPILE` 会透传过去）并装进 rootfs，结尾打印镜像里到底有哪几个文件；`WITH_NPU=0` 或 `NO_DOWNLOAD=1` 跳过，`NPU_DIR` 可指向已备好的目录。抓取失败只 WARN，不会因为一个可选的专有 blob 打断整个镜像构建。

⚠️ **对外发布之前必须 `WITH_NPU=0`**：这两个 `.so` 是专有二进制，上游镜像仓**没有 LICENSE 文件**。在自己的板子上用，和把它们打包进社区镜像，不是同一件事。

模型侧仍然缺一环：把 ONNX/Caffe/TF 编成 NBG 的 **ACUITY Toolkit** 是全志通过自家网盘分发的 x86 工具，不在这个 SDK 仓里，本仓库也不镜像它。所以当前能力是"**能跑现成的 `.nb`，不能自己编新模型**"。检查一个模型能不能用，看它的 `Target:` 是不是 `0x1000003b`（A733 上这颗 VIP9000 r02，与内核驱动读到的 `productID` 一致）：

```bash
nbinfo -b model.nbg        # 同仓 tools/nbinfo，x86-64 二进制，可在编译机上直接跑
```

SDK 自带的 `examples/vpm_run/operator/v2/network_binary.nb` 的 `Target:` 是 `0x10000016`，**在这块板子上加载不了**，别拿它当自检样本。

---

## 8. 已核对 / 待核对

镜像产物已用 `debugfs` / `tools/inimgscan.py` 逐项核对：分区表（`start=65536`）、blob 区与源 blob 逐字节一致、`uImage`/`uInitrd` legacy 头两处 CRC 均 OK、`/boot` 落位、`fstab` UUID == 文件系统 UUID（对不上会让 `systemd-fstab-generator` 死等 90 s）、`machine-id` 为 0 字节、无 SSH host key（`sshd` 保持自启，host key 由首启的 `sshdgenkeys.service` 生成）、`getty@ttyS0` 与 `aic8800-bt` 已 enable、`/etc/pacman.conf` 的 `IgnorePkg` 落在 `[options]` 内、`/etc/resolv.conf` 指回 `systemd-resolved` stub、`/home/alarm` 属主 `1000:1000` 未被 user namespace 打回 root。（注意：`debugfs` 对截断的文件系统镜像会报 `Can't read a block bitmap`，要么用完整分区，要么用 `tools/inimgscan.py` 直接在裸镜像里定位并校验 legacy 头。）

### 8.1 已在实机跑通（`7.4.0-sun60i-net+` + Arch，2026-12-25）

测试手法要老实写明：当时卡上还是旧的错误镜像（`ih_os=9`、`rootdev=/dev/mmcblk0p1`），内核头是在 U-Boot 里用 `mw.b` 就地把 `ih_os` 改成 `5` 并重算 `ih_hcrc` 后 `bootm` 起来的，`root=` 也是手写的 `PARTUUID=4e45380f-01`。所以这轮证明的是**内核 + DTB + 主线 root 解析 + Arch 用户态**，而**不是**产物自身的 `boot.scr` 自动引导链。已确认：

- `Linux opi4pro-arch 7.4.0-sun60i-net+ ... aarch64 GNU/Linux` 起来，`VFS: Mounted root`，`findmnt` = `/dev/mmcblk2p1`，`EXT4-fs (mmcblk2p1): re-mounted ... r/w`——`root=PARTUUID=` 在无 initramfs 下由内核自己解析，红线成立。
- `systemctl is-system-running` = `running`（修完 `aic8800-bt.service` 之后），`systemctl list-jobs` 为空，`systemctl --failed` 为空。
- `scripts/verify-board.sh`：**14 PASS / 2 WARN / 0 FAIL**，dmesg `0 WARNING/BUG/Oops/Call Trace`；8 核（A55 1794 / A76 2002）、5 温区、`powervr` + `sunxi-drm`、ES8389 + HDMI 双声卡、主线 `sun6i_dma`、`/dev/vipcore`、`/dev/cedar_dev`、6 个 USB 主机控制器、PCIe RC（下挂 `465.8 GiB` NVMe）、`/dev/rtc0`、策略路由、`pacman -Dk` 健康。两个 WARN 分别是：`/boot/uImage-<KREL>` 不存在（本卡是无 tag 名，属正常），以及蓝牙无 BlueZ 用户态（见第 6 节）。
- `hciattach_opi` 成功（`Done setting line discpline`），`hci0` 挂在 `ttyS1` 下。
- **修正后的产物已烧卡并冷启动进入 Arch Linux**（2026-12-25）。这一轮跑的是产物自身的 `boot.scr → uImage + uInitrd + dtb`，没有任何 RAM 改写，`ih_os=5` 与“不固定 `rootdev=`”两项修正都经受了实机检验。它还顺带把 `data abort` 定了性：`boot.cmd:61/87` 是无条件 `load ... uInitrd` + `bootm ${kernel_addr_r} ${ramdisk_addr_r} ${fdt_addr_r}`，空 cpio 若能触发 abort 这张卡就起不来，所以那次 abort 归因于 bench 端 RAM 打补丁路径，不是产物缺陷。**待补**：这一轮串口控制台在用户自己的 minicom 会话里，我这侧没有留下抓取，所以 `/proc/cmdline` 的 `root=PARTUUID=` 逐字核对与 `verify-board.sh` 在新卡上的全项复跑还欠一次。

### 8.2 仍欠的

1. **新卡上的收尾核对**：`cat /proc/cmdline` 确认是 `root=PARTUUID=` 而不是 `/dev/mmcblk0p1`，以及在新卡上重跑一次 `scripts/verify-board.sh`（上一轮的 14 PASS 是 RAM 修补引导拿到的）。
2. `hciattach_opi` 多次冷启的一次成功率（Debian 上偶发失败，需第二次 `btwrite` 脉冲）。
3. PowerVR 用户态：`rogue_36.56.104.183_v1.fw` 已随 `FW_DIR` 打进 `/usr/lib/firmware/powervr`，`powervr.ko` 与 `10-sunxi-drm.conf` 也已就位；剩下要验的是开源 Vulkan/Zink 在 Arch 当前 Mesa 版本上真的能起来。
4. NPU：镜像已带 `libNBGlinker.so` + `libVIPhal.so` + `vpm_run`（第 7 节）。上板要验两件事——`ls -l /dev/vipcore` 是否由 udev 依 `MODULE_DEVICE_TABLE(of)` 里的 `allwinner,npu` 自动创建（已确认存在），以及 `vpm_run <Target=0x1000003b 的模型>` 真能跑出结果（**未验**）。
5. `install-safe-arch.sh` 的旁路安装 + `orangepiEnv.txt` 手工切换全流程演练（含回退）。
6. 可选补丁：`bluez`（把 `hci0` 拉起来）、`usbutils`（用户方便，验收脚本已不再依赖）。

> 空 cpio 的 `comp=0` uInitrd 已在真实烧录产物的完整 `bootm <kernel> <ramdisk> <fdt>` 路径上跑通，因此“改成 gzip”只是一个**保留的后备方案**，目前不需要动。
