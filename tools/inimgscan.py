#!/usr/bin/env python3
"""Find Legacy uImage/uInitrd headers *inside* a raw disk image, no loop mount.

debugfs cannot open a truncated filesystem slice and a full 3.7 GiB extraction
does not fit the build host's /tmp quota. ih_name sits at offset 32 of a 64-byte
image_header_t, so searching for the name and stepping back 32 bytes locates the
header exactly where it was written into the partition - which is the byte
level we actually have to trust.
"""
import mmap
import struct
import sys
import zlib

OS = {5: "linux", 9: "openwrt"}
ARCH = {2: "arm", 22: "arm64"}
TYPE = {2: "kernel", 3: "ramdisk", 6: "script"}
FIELDS = ">7IBBBB32s"


def report(mm, off, want_type, where):
    data = mm[off - 32:off + 32]
    magic, hcrc, ts, size, load, ep, dcrc, os_, arch, typ, comp, name = struct.unpack(FIELDS, data)
    hdr = bytearray(data)
    hdr[4:8] = bytes(4)
    calc = zlib.crc32(bytes(hdr)) & 0xFFFFFFFF
    errs = []
    if magic != 0x27051956:
        errs.append(f"magic={magic:#x}")
    if os_ != 5:
        errs.append(f"ih_os={OS.get(os_, '?')} ({os_}) -> U-Boot: 'Unknown OS ({os_})'")
    if arch != 2:
        errs.append(f"ih_arch={ARCH.get(arch, '?')} ({arch}) -> must be 2 (arm)")
    if typ != want_type:
        errs.append(f"ih_type={TYPE.get(typ, typ)} ({typ}) -> expected {TYPE[want_type]}")
    if calc != hcrc:
        errs.append(f"ih_hcrc={hcrc:#010x} != computed {calc:#010x}")
    label = name.split(bytes(1))[0].decode("ascii", "replace")
    print(f"{where}: off={off - 32} name={label!r} size={size} load={load:#010x} "
          f"os={os_} arch={arch} type={typ} comp={comp} -> {'OK' if not errs else 'BAD'}")
    for e in errs:
        print(f"    ERROR: {e}")
    return 0 if not errs else 1


def scan(mm, needle, want_type):
    rc, pos, hits, skipped = 0, 0, 0, 0
    while True:
        off = mm.find(needle, pos)
        if off < 0:
            break
        pos = off + 1
        # A Legacy container starts with IH_MAGIC 32 bytes before its name. Text
        # in the rootfs (install scripts mentioning /boot/uInitrd-...) can
        # collide with the needle and is not a header.
        if mm[off - 32:off - 28] != b"\x27\x05\x19\x56":
            skipped += 1
            continue
        hits += 1
        rc |= report(mm, off, want_type, f"[{needle.decode()}]")
    if not hits:
        print(f"[{needle.decode()}]: NO LEGACY HEADER FOUND in image")
        rc = 1
    if skipped:
        print(f"[{needle.decode()}]: {skipped} non-header text match(es) ignored")
    return rc


def dump_env(mm, needle):
    off = mm.find(needle)
    if off < 0:
        print(f"env file '{needle.decode()}' NOT FOUND")
        return 1
    blob = mm[off:off + 400]
    end = blob.find(bytes(8))
    blob = blob[:end if end > 0 else 400]
    print(f"--- orangepiEnv.txt at off={off} ---")
    for line in blob.decode("utf-8", "replace").splitlines():
        line = line.strip(bytes(1).decode("latin-1"))
        if line:
            print(f"    {line}")
    print(f"--- rootdev pinned? {'YES' if b'rootdev=' in blob else 'NO (boot.scr uses PARTUUID)'}")
    return 0


if __name__ == "__main__":
    path = sys.argv[1]
    rc = 0
    with open(path, "rb") as fh:
        with mmap.mmap(fh.fileno(), 0, access=mmap.ACCESS_READ) as mm:
            rc |= scan(mm, b"Linux-7.4.0-sun60i-net+", 2)
            rc |= scan(mm, b"uInitrd-7.4.0-sun60i-net+", 3)
            rc |= dump_env(mm, b"verbosity=")
    sys.exit(rc)
