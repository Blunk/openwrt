#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""
Build images for AVM boot loaders (EVA) that boot AVM's FIT container, as
used by FRITZ!OS 8 on Qualcomm based FRITZ! devices.

The container is an "AVM FIT": a little-endian header (magic 0xfeed000d,
length), a 64 byte signature block (zero: EVA does not check it) and a
flattened device tree in the format of a U-Boot FIT image. EVA's parser is
stricter than U-Boot's: it needs the properties in the order AVM writes
them (description before timestamp, a hash node's algo before its value),
which mkimage does not keep. So the tree is written here directly.

kernel: a FIT with the (lzma compressed) kernel and device tree, in an AVM
        FIT container. This is what the boot loader reads from the kernel
        partition (fit0/fit1) and what EVA writes there on an upload.
eva:    the RAM image for an EVA upload: the kernel container nested in a
        second one, next to the root file system, which EVA loads to RAM
        and the kernel maps as MTD "rootfs" (phram, from the kernel
        arguments EVA passes).
"""

import argparse
import os
import struct
import sys
import time
import zlib

FDT_BEGIN_NODE = 1
FDT_END_NODE = 2
FDT_PROP = 3
FDT_END = 9

AVM_FIT_MAGIC = 0xFEED000D


class Fdt:
    """Writes a flattened device tree, nodes and properties in call order."""

    def __init__(self):
        self.struct = b""
        self.strings = b""
        self.string_offsets = {}

    def _pad(self):
        self.struct += b"\0" * (-len(self.struct) % 4)

    def _string(self, name):
        if name not in self.string_offsets:
            self.string_offsets[name] = len(self.strings)
            self.strings += name.encode() + b"\0"
        return self.string_offsets[name]

    def begin(self, name):
        self.struct += struct.pack(">I", FDT_BEGIN_NODE) + name.encode() + b"\0"
        self._pad()

    def end(self):
        self.struct += struct.pack(">I", FDT_END_NODE)

    def prop(self, name, data):
        self.struct += struct.pack(">III", FDT_PROP, len(data), self._string(name))
        self.struct += data
        self._pad()

    def u32(self, name, value):
        self.prop(name, struct.pack(">I", value))

    def str(self, name, value):
        self.prop(name, value.encode() + b"\0")

    def crc32(self, data):
        self.begin("hash_0")
        self.str("algo", "crc32")
        self.u32("value", zlib.crc32(data))
        self.end()

    def build(self):
        body = self.struct + struct.pack(">I", FDT_END)
        rsvmap = b"\0" * 16
        off_struct = 40 + len(rsvmap)
        off_strings = off_struct + len(body)
        total = off_strings + len(self.strings)
        header = struct.pack(">10I", 0xD00DFEED, total, off_struct, off_strings,
                             40, 17, 16, 0, len(self.strings), len(body))
        return header + rsvmap + body + self.strings


def avm_wrap(blob):
    return struct.pack("<II", AVM_FIT_MAGIC, len(blob)) + b"\0" * 64 + blob


def root_props(fdt, args):
    fdt.str("description", args.description)
    fdt.u32("timestamp", int(os.environ.get("SOURCE_DATE_EPOCH", time.time())))
    fdt.u32("avm,gu-version", args.gu_version)


def read(path):
    with open(path, "rb") as f:
        return f.read()


def kernel(args):
    kern = read(args.kernel)
    dtb = read(args.dtb)
    p = args.prefix

    fdt = Fdt()
    fdt.begin("")
    root_props(fdt, args)
    fdt.begin("images")

    fdt.begin(p + "_kernel")
    fdt.str("description", "Linux kernel")
    fdt.u32("#address-cells", 1)
    fdt.prop("data", kern)
    fdt.str("type", "kernel")
    fdt.str("arch", args.arch)
    fdt.str("os", "linux")
    fdt.str("compression", args.compression)
    fdt.u32("load", args.load)
    fdt.u32("entry", args.load)
    fdt.crc32(kern)
    fdt.end()

    fdt.begin(p + "_flat_dt_0")
    fdt.str("description", "Device tree")
    fdt.u32("#address-cells", 1)
    fdt.prop("data", dtb)
    fdt.str("type", "flat_dt")
    fdt.str("arch", args.arch)
    fdt.str("compression", args.compression)
    fdt.u32("load", args.dtb_load)
    fdt.crc32(dtb)
    fdt.end()

    fdt.end()
    fdt.begin("configurations")
    fdt.str("default", p + "_config_0")
    fdt.begin(p + "_config_0")
    fdt.str("kernel", p + "_kernel")
    fdt.str("fdt", p + "_flat_dt_0")
    fdt.end()
    fdt.end()
    fdt.end()
    return avm_wrap(fdt.build())


def eva(args):
    kern = read(args.kernel)
    root = read(args.rootfs)
    p = args.prefix

    if root[:4] != b"hsqs":
        sys.exit("%s: not a squashfs" % args.rootfs)
    # The overlay goes right after the squashfs in RAM (fstools: bytes_used
    # rounded up to 64 KiB). RAM keeps much of its content over a short power
    # cut, so mark it for formatting: a stale overlay must not be mounted.
    used = struct.unpack_from("<Q", root, 40)[0]
    root = root[:used]
    root += b"\0" * (-used % 0x10000) + b"\xde\xad\xc0\xde"
    root += b"\0" * (-len(root) % 0x1000)
    if len(root) > args.rootfs_size:
        sys.exit("root file system: %d bytes, over the %d bytes EVA loads it to"
                 % (len(root), args.rootfs_size))

    fdt = Fdt()
    fdt.begin("")
    root_props(fdt, args)
    fdt.begin("images")

    fdt.begin(p + "_kernel")
    fdt.str("description", "Kernel FIT")
    fdt.str("avm,variants", "")
    fdt.u32("#address-cells", 1)
    fdt.prop("data", kern)
    fdt.str("type", "avm,fit")
    fdt.str("arch", args.arch)
    fdt.str("os", "linux")
    fdt.str("compression", "none")
    fdt.u32("load", args.load)
    fdt.end()

    fdt.begin(p + "_squashFS_filesystem")
    fdt.str("description", "Root file system")
    fdt.u32("avm,image-version", 1)
    fdt.u32("#address-cells", 1)
    fdt.u32("avm,data-align", 0x1000)
    fdt.prop("data", root)
    fdt.str("type", "filesystem")
    fdt.str("compression", "none")
    fdt.u32("load", args.rootfs_load)
    fdt.str("avm,kernel-args", "phram.phram=rootfs,0x%x,0x%x"
            % (args.rootfs_load, args.rootfs_size))
    fdt.crc32(root)
    fdt.end()

    fdt.end()
    fdt.begin("configurations")
    fdt.str("default", p + "_config_1")
    fdt.begin(p + "_config_1")
    fdt.str("kernel", p + "_kernel")
    fdt.str("squashFS", p + "_squashFS_filesystem")
    fdt.end()
    fdt.end()
    fdt.end()
    return avm_wrap(fdt.build())


def main():
    num = lambda x: int(x, 0)
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("kernel", "eva"):
        s = sub.add_parser(name)
        s.add_argument("--prefix", required=True,
                       help="node name prefix of the platform, e.g. maple_lowmem_HW275")
        s.add_argument("--description", default="OpenWrt")
        s.add_argument("--gu-version", type=num, default=0)
        s.add_argument("--arch", default="arm64")
        s.add_argument("--load", type=num, required=True, help="kernel load address")
        s.add_argument("--kernel", required=True)
        s.add_argument("-o", "--output", required=True)
    s = sub.choices["kernel"]
    s.add_argument("--dtb", required=True)
    s.add_argument("--dtb-load", type=num, required=True)
    s.add_argument("--compression", default="lzma",
                   help="of kernel and device tree (EVA: lzma, lc3 lp0 pb2)")
    s = sub.choices["eva"]
    s.add_argument("--rootfs", required=True)
    s.add_argument("--rootfs-load", type=num, required=True)
    s.add_argument("--rootfs-size", type=num, required=True)
    args = ap.parse_args()

    out = kernel(args) if args.cmd == "kernel" else eva(args)
    with open(args.output, "wb") as f:
        f.write(out)


if __name__ == "__main__":
    main()
