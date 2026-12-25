# Vendor U-Boot boot script (Allwinner A733 / Orange Pi 4 Pro)

`boot.cmd` is the mkimage source and `boot.scr` the compiled script that the
vendor U-Boot loads from `/boot/boot.scr` on a filesystem card.

**Provenance.** Both files come from
`Orangepi4pro_1.3.0_debian_trixie_desktop_xfce_linux6.18.62.img.xz`, extracted
read-only with `debugfs`:

    debugfs -R "dump /boot/boot.cmd"   <partition-image>
    debugfs -R "dump /boot/boot.scr"   <partition-image>

The same script also ships inside the image's own repair tool
(`/usr/sbin/u-boot_partition_fix.sh`, base64 + gzip payload) as `ref_boot.cmd` /
`ref_boot.scr`; the two copies have byte-identical payloads and identical
`boot.cmd` checksums, they differ only in the mkimage timestamp.

**Why it lives here.** It defines the boot contract every image produced by this
repo has to satisfy - `uImage`, `uInitrd`, `dtb/${fdtfile}`, and the keys of
`orangepiEnv.txt`. `scripts/build-image-arch.sh` installs `boot.scr` verbatim
rather than inventing a distro-specific boot script.

**Do not edit `boot.scr` directly.** Change nothing; if a different script is
ever needed, compile a new one on a host with `mkimage`:

    mkimage -A arm64 -T script -C none -d boot.cmd boot.scr

Note the container type: `arch=arm64`, `os=linux`, `type=script`. That is
independent of the `uImage` container, which must stay `-A arm` (32-bit) even
though the kernel is aarch64 - see `docs/hardware-reference.md` and
`tools/mkimage-legacy.py`.
