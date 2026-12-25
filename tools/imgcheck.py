#!/usr/bin/env python3
"""Assert the Legacy uImage/uInitrd headers of artifacts extracted from an image.

Written to a file (not inline) because the header padding is NUL bytes and the
shell transport rejects NUL in a command string.
"""
import struct
import sys
import zlib

OS = {5: "linux", 9: "openwrt", 0: "invalid"}
ARCH = {2: "arm", 22: "arm64"}
TYPE = {2: "kernel", 3: "ramdisk", 6: "script"}
COMP = {0: "none", 1: "gzip", 2: "bzip2", 3: "lzma", 4: "lzo", 5: "lz4", 6: "zstd"}

# image_header_t: 7 BE u32, then os/arch/type/comp, then 32-byte name.
FIELDS = ">7IBBBB32s"


def check(path, want_type):
    data = open(path, "rb").read(64)
    if len(data) < 64:
        return f"{path}: TOO SHORT ({len(data)} bytes) - not a legacy container"
    magic, hcrc, ts, size, load, ep, dcrc, os_, arch, typ, comp, name = struct.unpack(FIELDS, data)

    # ih_hcrc covers the whole header with the field itself zeroed.
    hdr = bytearray(data)
    hdr[4:8] = bytes(4)
    calc = zlib.crc32(bytes(hdr)) & 0xFFFFFFFF

    errs = []
    if magic != 0x27051956:
        errs.append(f"magic={magic:#x} != 0x27051956")
    if os_ != 5:
        errs.append(f"ih_os={OS.get(os_, '?')} ({os_}); U-Boot would say "
                    f"'booting os 'Unknown OS' ({os_}) is not supported' - must be 5 (linux)")
    if arch != 2:
        errs.append(f"ih_arch={ARCH.get(arch, '?')} ({arch}); must be 2 (arm) even for an "
                    f"ARM64 payload - the Allwinner U-Boot is a 32-bit image")
    if typ != want_type:
        errs.append(f"ih_type={TYPE.get(typ, '?')} ({typ}); expected {TYPE[want_type]} ({want_type})")
    if calc != hcrc:
        errs.append(f"ih_hcrc={hcrc:#010x} != computed {calc:#010x}")

    label = name.split(bytes(1))[0].decode("ascii", "replace")
    state = "OK" if not errs else "BAD"
    line = (f"{path}: {ARCH.get(arch, arch)} {OS.get(os_, os_)} {TYPE.get(typ, typ)} "
            f"({COMP.get(comp, comp)}) size={size} load={load:#010x} name={label!r} -> {state}")
    return line, errs


if __name__ == "__main__":
    rc = 0
    for arg in sys.argv[1:]:
        path, _, want = arg.partition(":")
        res = check(path, int(want or 2))
        if isinstance(res, str):
            print(res)
            rc = 1
            continue
        line, errs = res
        print(line)
        for e in errs:
            print(f"    ERROR: {e}")
        rc = rc or (1 if errs else 0)
    sys.exit(rc)
