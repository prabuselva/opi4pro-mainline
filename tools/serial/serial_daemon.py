#!/usr/bin/env python3
"""Hold a USB-TTL serial port (115200 8N1), log RX to a file, and accept TX via FIFO.

Usage:
    serial_daemon.py [SERIAL_DEV] [LOG_FILE] [FIFO_PATH]

Falls back to environment variables SERIAL_DEV, SERIAL_LOG, SERIAL_FIFO.

FIFO protocol (one line per command):
    @autobreak on|off   -> spam space when U-Boot prints "stop autoboot"
    @ctrlc              -> send Ctrl-C (0x03)
    @sysrq <key>        -> send serial break + SysRq key
    @raw <text>         -> send text without trailing CR
    <anything else>     -> send text char-by-char, then CR
"""
import os
import select
import sys
import termios
import threading
import time

DEV = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("SERIAL_DEV", "")
LOG = os.path.expanduser(
    sys.argv[2] if len(sys.argv) > 2 else os.environ.get("SERIAL_LOG", "~/opi-boot.log")
)
FIFO = sys.argv[3] if len(sys.argv) > 3 else os.environ.get("SERIAL_FIFO", "/tmp/opi-serial.fifo")
CHAR_DELAY = float(os.environ.get("SERIAL_CHAR_DELAY", "0.008"))

if not DEV:
    sys.stderr.write("ERROR: SERIAL_DEV not specified (pass arg 1 or set SERIAL_DEV).\n")
    sys.exit(1)

fd = os.open(DEV, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
attrs = termios.tcgetattr(fd)
iflag, oflag, cflag, lflag, ispeed, ospeed, cc = attrs
iflag = 0
oflag = 0
lflag = 0
cflag = termios.CS8 | termios.CREAD | termios.CLOCAL
cc[termios.VMIN] = 0
cc[termios.VTIME] = 0
termios.tcsetattr(
    fd,
    termios.TCSANOW,
    [iflag, oflag, cflag, lflag, termios.B115200, termios.B115200, cc],
)

logf = open(LOG, "ab", buffering=0)
lock = threading.Lock()
state = {"autobreak": False, "tail": b""}


def write_bytes(data: bytes, delay: float = CHAR_DELAY) -> None:
    with lock:
        for ch in data:
            os.write(fd, bytes([ch]))
            if delay:
                time.sleep(delay)


def reader() -> None:
    while True:
        r, _, _ = select.select([fd], [], [], 0.5)
        if not r:
            continue
        try:
            data = os.read(fd, 4096)
        except BlockingIOError:
            continue
        if not data:
            continue
        logf.write(data)
        buf = state["tail"] + data
        state["tail"] = buf[-200:]
        if state["autobreak"] and b"stop autoboot" in buf:
            state["tail"] = b""
            for _ in range(15):
                write_bytes(b" ", 0)
                time.sleep(0.03)
            logf.write(b"\n[daemon: autoboot interrupted]\n")


threading.Thread(target=reader, daemon=True).start()

if not os.path.exists(FIFO):
    os.mkfifo(FIFO)
logf.write(f"\n[daemon: started on {DEV} at {time.ctime()}]\n".encode())

while True:
    with open(FIFO, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            if line.startswith("@autobreak"):
                parts = line.split()
                state["autobreak"] = len(parts) > 1 and parts[-1] == "on"
                logf.write(f"\n[daemon: autobreak={state['autobreak']}]\n".encode())
            elif line == "@ctrlc":
                write_bytes(b"\x03", 0)
            elif line.startswith("@sysrq "):
                ch = line.split(None, 1)[1][0].encode()
                with lock:
                    termios.tcsendbreak(fd, 0)
                    time.sleep(0.05)
                    os.write(fd, ch)
                logf.write(f"\n[daemon: sysrq {ch.decode()}]\n".encode())
            elif line.startswith("@raw "):
                write_bytes(line[5:].encode())
            else:
                write_bytes(line.encode() + b"\r")
