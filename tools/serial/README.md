# Host Serial Automation Tools

Lightweight Python/Bash tooling for unattended U-Boot side-by-side testing and recovery over a 115200 8N1 USB-TTL console (tested on macOS & Linux).

## Setup

1. Copy `.env.local.example` to `.env.local` at the repository root and set `SERIAL_DEV`, `ROOT_PARTUUID`, and `BOARD_IPS`.
2. Start `serial_daemon.py` in a dedicated terminal or background session:
   ```bash
   source .env.local
   python3 tools/serial/serial_daemon.py "$SERIAL_DEV" "$SERIAL_LOG" "$SERIAL_FIFO"
   ```

## Usage

- **Send a single U-Boot or Linux console command and capture output**:
  ```bash
  python3 tools/serial/sercmd.py --wait "=>" --timeout 10 -- "printenv kernel_release"
  ```
- **Interrupt autoboot on next reboot**:
  ```bash
  echo "@autobreak on" > "${SERIAL_FIFO:-/tmp/opi-serial.fifo}"
  ```
- **Send SysRq reboot (`b`) if Linux console is responsive**:
  ```bash
  echo "@sysrq b" > "${SERIAL_FIFO:-/tmp/opi-serial.fifo}"
  ```
- **Run full side-by-side test boot with 16s hardware watchdog**:
  ```bash
  UIMAGE_PATH=/boot/uImage-7.3.8-a733-test \
  DTB_PATH=/boot/dtb-7.3.8-a733-test/allwinner/sun60i-a733-orangepi-4-pro.dtb \
  ARM_WDT=1 \
  ./tools/serial/boot_test.sh
  ```

> [!NOTE]
> If a broken `&pio` / `&r_pio` DTS causes `2000000.pinctrl` probe failure, `uart0` stays in write-only `earlycon` mode and serial SysRq cannot be received — a physical power-cycle is required. Because `boot_test.sh` never touches `/boot/orangepiEnv.txt`, power-cycling immediately falls back to the default known-good kernel.
