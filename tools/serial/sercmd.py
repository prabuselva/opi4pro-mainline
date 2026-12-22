#!/usr/bin/env python3
"""Send a command via serial_daemon FIFO and print newly captured serial output.

Usage:
    sercmd.py [--log PATH] [--fifo PATH] [--wait REGEX] [--timeout SEC] [--idle SEC] -- "command"
Without a command, waits for and prints new log output.
"""
import argparse
import os
import re
import time

DEFAULT_LOG = os.path.expanduser(os.environ.get("SERIAL_LOG", "~/opi-boot.log"))
DEFAULT_FIFO = os.environ.get("SERIAL_FIFO", "/tmp/opi-serial.fifo")

parser = argparse.ArgumentParser()
parser.add_argument("--log", default=DEFAULT_LOG, help="serial daemon log file")
parser.add_argument("--fifo", default=DEFAULT_FIFO, help="serial daemon FIFO path")
parser.add_argument("--wait", default=None, help="regex that ends the wait")
parser.add_argument("--timeout", type=float, default=15.0)
parser.add_argument("--idle", type=float, default=2.0, help="stop after idle period if no --wait")
parser.add_argument("cmd", nargs="?")
args = parser.parse_args()

log_path = os.path.expanduser(args.log)
start = os.path.getsize(log_path) if os.path.exists(log_path) else 0

if args.cmd is not None:
    with open(args.fifo, "w", encoding="utf-8") as f:
        f.write(args.cmd + "\n")

t0 = time.time()
last_size = start
last_change = t0
timed_out = False

while True:
    time.sleep(0.2)
    size = os.path.getsize(log_path) if os.path.exists(log_path) else 0
    if size != last_size:
        last_size = size
        last_change = time.time()
    with open(log_path, "rb") as f:
        f.seek(start)
        out = f.read().decode("utf-8", "replace")
    if args.wait and re.search(args.wait, out):
        time.sleep(0.3)
        break
    if not args.wait and time.time() - last_change > args.idle and time.time() - t0 > 0.5:
        break
    if time.time() - t0 > args.timeout:
        timed_out = True
        break

with open(log_path, "rb") as f:
    f.seek(start)
    final_out = f.read().decode("utf-8", "replace").replace("\r", "")

if timed_out:
    final_out += "\n[sercmd: timeout]"

print(final_out)
