#!/usr/bin/env python3
"""Pack a raw file into a U-Boot legacy (uImage) container.

Drop-in replacement for the small subset of `mkimage` this project needs, for
build hosts that do not have `uboot-tools` installed:

    tools/mkimage-legacy.py -A arm -O linux -T kernel -C none \
        -a 0x41000000 -e 0x41000000 -n "Linux kernel" -d Image uImage
    tools/mkimage-legacy.py -l uImage

The 64-byte legacy header is

    u32 ih_magic   0x27051956
    u32 ih_hcrc    crc32(header[0:64]) with ih_hcrc zeroed
    u32 ih_time    creation timestamp (honours $SOURCE_DATE_EPOCH)
    u32 ih_size    payload length
    u32 ih_load    load address          (0 when -a is omitted)
    u32 ih_ep      entry point            (0 when -e is omitted)
    u32 ih_dcrc    crc32(payload)
    u8  ih_os, ih_arch, ih_type, ih_comp
    u8  ih_name[32]

Only `ih_hcrc` depends on the rest of the header, so the payload CRC is computed
first, the header is assembled with `ih_hcrc` zeroed, and the result is written
once. This matches what upstream mkimage emits; verify with:

    diff <(mkimage ... -d Payload a.img) <(mkimage-legacy.py ... -d Payload b.img)

The OS/ARCH/TYPE/COMP codes come from the `ih_os`, arch, `image_type_t` and
`ih_comp` enums in upstream `include/image.h` (`IH_OS_LINUX == 5`,
`IH_ARCH_ARM == 2`, `IH_TYPE_KERNEL == 2`, `IH_COMP_NONE == 0`). Getting these
wrong is not cosmetic: U-Boot rejects the image with
`ERROR: booting os 'Unknown OS' (N) is not supported`.

Exit codes: 0 ok, 1 usage/IO error, 2 verification requested and failed.
"""

from __future__ import annotations

import argparse
import os
import struct
import sys
import zlib

IH_MAGIC = 0x27051956
IH_NLEN = 32

OS_TYPES = {
    "invalid": 0, "openbsd": 1, "netbsd": 2, "freebsd": 3, "bsd": 4, "linux": 5,
    "svr4": 6, "esix": 7, "solaris": 8, "irix": 9, "sco": 10, "dell": 11,
    "ncr": 12, "lynxos": 13, "vxworks": 14, "psos": 15, "qnx": 16, "u-boot": 17,
    "rtems": 18, "artos": 19, "unity": 20, "integrity": 21, "ose": 22,
    "plan9": 23, "openrtos": 24, "atf": 25, "tee": 26, "opensbi": 27,
    "efi": 28, "elf": 29,
}
ARCH_TYPES = {
    "invalid": 0, "alpha": 1, "arm": 2, "i386": 3, "ia64": 4, "mips": 5,
    "mips64": 6, "ppc": 7, "s390": 8, "sh": 9, "sparc": 10, "sparc64": 11,
    "m68k": 12, "nios": 13, "microblaze": 14, "nios2": 15, "blackfin": 16,
    "avr32": 17, "st200": 18, "sandbox": 19, "nds32": 20, "openrisc": 21,
    "arm64": 22, "arc": 23, "x86_64": 24, "xtensa": 25, "riscv": 26,
}
IMAGE_TYPES = {
    "invalid": 0, "standalone": 1, "kernel": 2, "ramdisk": 3, "multi": 4,
    "firmware": 5, "script": 6, "filesystem": 7, "flat": 8, "kwbimage": 9,
    "imximage": 10, "ublimage": 11, "omapimage": 12, "aisimage": 13,
    "kernel_noload": 14, "pblimage": 15, "mxsimage": 16, "gpimage": 17,
    "atmelimage": 18, "socfpgaimage": 19, "x86_setup": 20, "lpc32xximage": 21,
    "loadable": 22, "rkimage": 23, "rksd": 24, "rkspi": 25, "zynqimage": 26,
    "zynqmpimage": 27, "zynqmpbif": 28, "fpga": 29, "vybridimage": 30,
    "tee": 31, "firmware_ivt": 32, "pmmc": 33, "stm32image": 34,
    "socfpgaimage_v1": 35, "mtkimage": 36, "imx8mimage": 37, "imx8image": 38,
    "copro": 39, "sunxi_egon": 40, "sunxi_toc0": 41, "fdt_legacy": 42,
    "renesas_spkg": 43, "starfive_spl": 44, "tfa_bl31": 45,
    "stm32image_v2": 46, "amlimage": 47,
}
COMPRESSION_TYPES = {
    "none": 0, "gzip": 1, "bzip2": 2, "lzma": 3, "lzo": 4, "lz4": 5, "zstd": 6,
}

NAMES = {
    "os": {v: k for k, v in OS_TYPES.items()},
    "arch": {v: k for k, v in ARCH_TYPES.items()},
    "type": {v: k for k, v in IMAGE_TYPES.items()},
    "comp": {v: k for k, v in COMPRESSION_TYPES.items()},
}


def _table(spec: dict[str, int], label: str, value: str) -> int:
    try:
        return spec[value]
    except KeyError:
        raise SystemExit(
            f"mkimage-legacy: unsupported {label} '{value}' "
            f"(choose one of: {', '.join(sorted(spec))})"
        )


def build_header(*, os_id: int, arch_id: int, type_id: int, comp_id: int,
                 load: int, ep: int, name: str, size: int, dcrc: int,
                 time_stamp: int) -> bytes:
    """Assemble the 64-byte legacy header, ih_hcrc included."""
    raw_name = name.encode("utf-8")[:IH_NLEN]
    raw_name += b"\0" * (IH_NLEN - len(raw_name))
    # Everything except ih_hcrc first; the CRC covers the header with that
    # field zeroed, so pack it with a placeholder and patch afterwards.
    header = struct.pack(
        ">7I4B32s",
        IH_MAGIC,
        0,                    # ih_hcrc placeholder
        time_stamp,
        size,
        load,
        ep,
        dcrc,
        os_id, arch_id, type_id, comp_id,
        raw_name,
    )
    hcrc = zlib.crc32(header) & 0xFFFFFFFF
    return header[:4] + struct.pack(">I", hcrc) + header[8:]


def parse_header(blob: bytes) -> dict[str, object]:
    if len(blob) < 64:
        raise ValueError(f"short header: {len(blob)} bytes")
    (magic, hcrc, time_stamp, size, load, ep, dcrc) = struct.unpack_from(">7I", blob, 0)
    os_id, arch_id, type_id, comp_id = struct.unpack_from(">4B", blob, 28)
    name = blob[32:64].split(b"\0")[0].decode("utf-8", "replace")
    if magic != IH_MAGIC:
        raise ValueError(f"bad magic 0x{magic:08x} (expected 0x{IH_MAGIC:08x})")
    zeroed = bytearray(blob[:64])
    zeroed[4:8] = b"\0\0\0\0"
    calc_hcrc = zlib.crc32(bytes(zeroed)) & 0xFFFFFFFF
    return {
        "hcrc": hcrc,
        "hcrc_ok": calc_hcrc == hcrc,
        "time": time_stamp,
        "size": size,
        "load": load,
        "ep": ep,
        "dcrc": dcrc,
        "os": NAMES["os"].get(os_id, f"#{os_id}"),
        "arch": NAMES["arch"].get(arch_id, f"#{arch_id}"),
        "type": NAMES["type"].get(type_id, f"#{type_id}"),
        "comp": NAMES["comp"].get(comp_id, f"#{comp_id}"),
        "name": name,
    }


def do_list(path: str) -> int:
    with open(path, "rb") as fh:
        blob = fh.read(64)
    info = parse_header(blob)
    payload = os.path.getsize(path) - 64
    dcrc_ok = True
    if payload != info["size"]:
        dcrc_ok = False
    else:
        acc = 0
        with open(path, "rb") as fh:
            fh.seek(64)
            while chunk := fh.read(1 << 20):
                acc = zlib.crc32(chunk, acc)
        dcrc_ok = (acc & 0xFFFFFFFF) == info["dcrc"]
    print(f"{path}: Legacy Image Header")
    print(f"  Image Name:   {info['name']}")
    print(f"  Created:      {info['time']}")
    print(f"  Image Type:   {info['arch']} {info['os']} "
          f"{info['type']} ({info['comp']})")
    print(f"  Data Size:    {info['size']} Bytes")
    print(f"  Load Address: 0x{info['load']:08x}")
    print(f"  Entry Point:  0x{info['ep']:08x}")
    print(f"  Header CRC:   0x{info['hcrc']:08x}  {'OK' if info['hcrc_ok'] else 'BAD'}")
    print(f"  Data CRC:     0x{info['dcrc']:08x}  {'OK' if dcrc_ok else 'BAD'}")
    return 0 if (info["hcrc_ok"] and dcrc_ok) else 2


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(
        prog="mkimage-legacy.py", description=__doc__.splitlines()[0],
    )
    ap.add_argument("-l", metavar="IMG", help="list/verify a legacy image")
    ap.add_argument("-A", dest="arch", help=f"architecture: {', '.join(sorted(ARCH_TYPES))}")
    ap.add_argument("-O", dest="os", default="linux", help="operating system (default linux)")
    ap.add_argument("-T", dest="type", default="kernel", help=f"image type (default kernel): {', '.join(sorted(IMAGE_TYPES))}")
    ap.add_argument("-C", dest="comp", default="none", help="compression of the payload as recorded in the header (the payload is copied verbatim, never (de)compressed)")
    ap.add_argument("-a", dest="load", default="0", help="load address")
    ap.add_argument("-e", dest="ep", default="0", help="entry point")
    ap.add_argument("-n", dest="name", default="", help="image name (max 32 bytes)")
    ap.add_argument("-d", dest="data", help="payload file to wrap")
    ap.add_argument("output", nargs="?", help="image to write")
    args = ap.parse_args(argv)

    if args.l:
        return do_list(args.l)

    if not args.data or not args.output:
        ap.error("-d <payload> and <output> are required (or use -l)")
    if not args.arch:
        ap.error("-A <arch> is required")

    load = int(args.load, 0)
    ep = int(args.ep, 0)
    time_stamp = int(os.environ.get("SOURCE_DATE_EPOCH", "0") or 0)

    with open(args.data, "rb") as fh:
        payload = fh.read()

    header = build_header(
        os_id=_table(OS_TYPES, "OS", args.os),
        arch_id=_table(ARCH_TYPES, "architecture", args.arch),
        type_id=_table(IMAGE_TYPES, "type", args.type),
        comp_id=_table(COMPRESSION_TYPES, "compression", args.comp),
        load=load,
        ep=ep,
        name=args.name,
        size=len(payload),
        dcrc=zlib.crc32(payload) & 0xFFFFFFFF,
        time_stamp=time_stamp,
    )
    tmp = f"{args.output}.tmp"
    with open(tmp, "wb") as fh:
        fh.write(header)
        fh.write(payload)
    os.replace(tmp, args.output)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
