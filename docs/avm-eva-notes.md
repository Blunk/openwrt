# AVM EVA boot loader: image format, alignment and size restrictions

EVA is AVM's boot loader (an ADAM2/ADAM3 derivative; the FTP banner is
`ADAM2 FTP Server ready`). It is reachable over FTP on `192.168.178.1:21`
right after power-on, for a short window, before it hands off to the firmware.
It is what a RAM-boot (`scripts/flashing/eva_ramboot.py`) or an on-flash
OpenWrt image has to satisfy.

This page collects everything established about EVA's image containers and, in
particular, its **alignment** and **size** restrictions, as found while porting
the AVM FRITZ!Powerline 1240 AX (IPQ5018). Facts are marked *measured* (seen on
hardware) or *inferred* (from stock images / disassembly) so later work knows
what still needs a device to confirm.

The 1240 AX is the device this branch adds. Two related Qualcomm FRITZ! devices
are mentioned only for contrast, because they bound what the 1240 AX's own EVA
does:

| Device | SoC / target | EVA image container | Kernel size cap? |
| --- | --- | --- | --- |
| **FRITZ!Powerline 1240 AX (HW275)** | IPQ5018 / qualcommax | **AVM FIT** (`0xfeed000d`) | **yes, ~16 MiB** |
| FRITZ!Box 4050 (HW287) | IPQ5018 / qualcommax | AVM FIT (`0xfeed000d`) | no |

The 4050 is the sibling that upstream already supports; the 1240 AX reuses its
AVM FIT tooling (`fit-avm` + `avm-header` + `avm-container`). The decisive
difference is the kernel size cap the 1240 AX has and the 4050 does not (§4.1).

> Older ath79 FRITZ! devices (e.g. the FRITZ!Repeater 2400, QCN5502) use an
> *earlier* EVA with a different, legacy container (`lzma2eva`, magic
> `0xfeed1281`), split on flash by `mtdsplit_eva`. That format is **rejected**
> by the 1240 AX's FRITZ!OS-8 EVA (`553`, test G below). It is described in
> §3.2 only to explain why it does not apply here.

---

## 1. Container format EVA accepts: AVM FIT (`0xfeed000d`)

The only container the 1240 AX / 4050 EVA will boot. Layout:

```
+-------------------------------------------------+
| le32  magic   = 0xfeed000d                      |
| le32  fdt_size (length of the FIT that follows) |
| 64 bytes      signature block                   |  <- see note
| FIT (flattened device tree image container)     |
| 8 bytes       0x00 padding after the FDT        |
+-------------------------------------------------+
```

- The 64-byte block matches no plain hash of the image; it is most likely a
  signature (ECDSA P-256 / Ed25519 are both 64 bytes). Whether EVA actually
  *enforces* it is **not** confirmed — the port zeroes it and still boots, so on
  these units it is either unchecked or satisfied by something else. (*inferred*)
- In tree this is produced by `fit-avm | avm-header` (shared with the 4050) and,
  for the 1240 AX RAM-recovery variant, by `scripts/avm-fit.py`
  (patch *scripts: add avm-fit.py for AVM FIT images*).
- The legacy `lzma2eva` container (`0xfeed1281`) is **not** accepted — feeding a
  `0xfeed1281` kernel to this EVA yields `553` (*measured*, test G below).

---

## 2. Structural restriction: FIT property **order**

EVA's FIT parser is order-sensitive. It wants the properties in **AVM's order**,
which `mkimage` does not reproduce:

- `mkimage` emits `/timestamp` first and the hash `value` before `algo`.
- EVA wants AVM's order: no leading timestamp, `algo` **before** `value`, and
  only the hashes AVM uses (a single `crc32`); extra hashes must be dropped.

A FIT with mkimage's order **hangs** EVA (not `553` — a hang; EVA then stays
dead until a power cycle). The same bytes written in AVM's order boot.
(*measured*, tests A/B/F below.)

In tree this is handled either by `fit-avm`'s `sed` fixups (algo before value,
drop extra hashes) or by `avm-fit.py`, which writes the tree directly in AVM's
order. Node names follow the stock layout (`maple_lowmem_HW275_*`).

### Image-format test matrix (1240 AX EVA, *measured* 2026-12-20)

Same kernel + squashfs in every case:

| # | Image | Result |
| --- | --- | --- |
| A | generic outer + generic inner (mkimage), raw DTB | `553` |
| B | generic outer (mkimage) + known-good inner | `553` |
| C | AVM-named outer via mkimage, root **not** 4 KiB padded | STOR hangs, EVA dead |
| D | C + root padded to 4 KiB | hangs (reproducible) |
| E | D built with plain `dtc` (AVM property order, crc32 precomputed) | **226, boots** |
| F | D repacked `dtc -I dtb -O dtb` (mkimage order, no trailing pad) | hangs |
| G | legacy `lzma2eva` (`0xfeed1281`) kernel | `553` |

Control: the known-good builder image → 226, boots.

Conclusion: this EVA takes **only** AVM's FIT container, its parser depends on
property **order**, and the filesystem payload must be **4 KiB aligned**.

---

## 3. Alignment restrictions

### 3.1 AVM FIT filesystem payload — pad to **4 KiB**

In an AVM FIT (RAM upload or `fit0`), the filesystem data node (the root
squashfs) must be padded to a **4 KiB (0x1000) boundary**. Unpadded, EVA's
`STOR` hangs and the loader is dead until the unit is power-cycled (test C).
Padding the root to 4 KiB is necessary (but not sufficient — order still
matters, tests D/F). (*measured*)

### 3.2 Legacy on-flash layout — kernel padded to **64 KiB**, squashfs at +0x100 (context only)

This is the older `0xfeed1281` / ath79 path and does **not** apply to the
1240 AX (whose rootfs is a UBI volume, not an on-flash squashfs split by
`mtdsplit_eva`). It is recorded only because it is the same loader family.

For that format, `mtdsplit_eva`
(`target/linux/generic/files/drivers/mtd/mtdsplit/mtdsplit_eva.c`) expects the
root squashfs at:

```
rootfs_offset = round_up(kernel_size, 0x10000) + 0x100
```

i.e. the kernel is padded up to the next **64 KiB (0x10000)** boundary, then a
`0x100`-byte dummy EVA squashfs sits in front of the real rootfs. This is an
**OpenWrt build convention**, realised by the image pipeline:

```
eva-image | pad-to 64k | append-squashfs-fakeroot-be | pad-to 256
```

Stock FRITZ!OS carries a valid EVA header but places its squashfs elsewhere, so
it fails that rootfs check. In stock `mtdsplit_eva` the failure returns
`-EINVAL`, which makes `add_mtd_partitions()` wipe the whole parent partition
table; a separate fleetwrt patch for the ath79 FRITZ!Repeater 2400 (*generic:
mtdsplit_eva: return -ENOENT when no EVA image is present*) changes it to
`-ENOENT`. That patch is **not part of this 1240 AX branch**.

### 3.3 RAM load address

On the 1240 AX, EVA loads the root squashfs of a RAM image to a fixed address:

```
0x43000000
```

The kernel maps it there as a `phram` MTD called `rootfs`, via the image's
`avm,kernel-args` cmdline and a matching `reserved-memory` node:

```dts
rootfs@43000000 {
    compatible = "phram";
    reg = <0 0x43000000 0 0x1600000>;   /* 22 MiB window */
    label = "rootfs";
};
```

Kernel load addresses `0x41000000` and `0x41200000` were both tried and are not
themselves a cause of failure. (*measured*)

---

## 4. Size restrictions

### 4.1 Kernel LZMA-decompression size cap (**1240 AX / HW275**): ~16 MiB

**This is the central size restriction.** This unit's EVA refuses to boot a
kernel whose **decompressed** size is above roughly **16 MiB**. It fails with
`553 Execution failed` *before* the jump to the kernel — i.e. in the FIT
load/decompress stage, not in the kernel.

Measured data points:

| Kernel | Decompressed size | Result |
| --- | --- | --- |
| stock arm32 FRITZ!OS kernel | `0xC65154` = 12.99 MiB | boots |
| OpenWrt plain arm64 | `0xC52008` = 12.3 MiB | accepted, kernel runs |
| OpenWrt trimmed "min" | `0xE50xxx` ≈ 14.32 MiB | under cap, accepted |
| (recovery target) | 13.8 MiB | boots |
| (recovery target) | 19.3 MiB | `553` |
| OpenWrt full initramfs | `0x1352008` = 20.3 MiB | `553` |

So the cap sits **between ~14.3 MiB (boots) and ~19.3 MiB (`553`)**, i.e.
"~16 MiB" as a working rule of thumb. (*measured*)

Consequences for this port:

- The full initramfs recovery built by the shared `avm-container` tooling
  (~21 MiB decompressed) **cannot** be RAM-booted on HW275. The sibling
  **FRITZ!Box 4050 (HW287) has no such limit**, so its standard initramfs
  recovery works there — HW275 specifically does not. (*measured*)
- The port therefore keeps kernel and root filesystem **separate**: a small
  kernel (under the cap) in the FIT, plus the root squashfs either in a UBI
  volume (cold boot) or loaded to RAM at `0x43000000` (EVA recovery). Keeping
  them apart is what holds the kernel under the cap.

Also established about the cap:

- The CRC in the FIT covers the **compressed** data (verified against the stock
  CRC `0x11943ae6`). The cap is on the **decompressed** output. (*measured*)
- Re-compressing with different LZMA props does not raise the cap; it is a
  decompression-buffer limit, not a props problem.

### 4.2 Flash kernel slot (`fit0`) budget: ~7 MiB

On the 1240 AX the kernel FIT is written to the `fit0` NAND partition
(`0xD40000`, **7 MiB** / `7168k`). The AVM FIT kernel must fit this slot *and*
stay under the decompression cap of §4.1 — two independent limits.

### 4.3 RAM map (1240 AX)

From EVA's environment (`GETENV`):

```
memsize          0x10000000   (256 MiB)
firstfreeaddress 0x4B000000
```

`eva_ramboot.py` is therefore driven with:

```
scripts/flashing/eva_ramboot.py --ram-base 0x40000000 --ram-size 0x10000000 \
    192.168.178.1 <image>-eva.bin
```

(The `--ram-base` / `--ram-size` options were added for devices whose RAM is
not at the lantiq default `0x80000000` + 128 MiB.)

---

## 5. LZMA parameters EVA's decoder expects

EVA's LZMA decoder on the 1240 AX expects AVM's stock parameters:

```
props byte 0x5d  ==  lc=3, lp=0, pb=2, dictionary 8 MiB
```

OpenWrt's `mkimage` default is `0x6d` (`lc=1, lp=2, pb=2`), which EVA does not
accept. `avm-fit.py` / `fit-avm` force `lc3 lp0 pb2` for both the kernel and the
DTB. (*measured* — re-compressing with `0x5d` was necessary, though not on its
own sufficient; order and the cap also apply.)

---

## 6. Operational gotchas (not strictly format, but EVA behaviour)

- **An EVA "RAM boot" writes flash.** On the 1240 AX, uploading an image via
  EVA writes the uploaded kernel's FIT node into the `fit0` slot — a plain
  "RAM boot touches no flash" assumption is **wrong** here. After the first
  arm64 upload, `fit0` no longer held stock 08.51. UBI volumes and `fit1`
  (the read-only backup slot) were left unchanged. (*measured*)
- **A failed upload bricks EVA until a power cycle.** After any `553` or hang,
  EVA stays dead and rejects further uploads (seen rejecting in ~8 s). A real
  power-cycle (carrier down→up) is required to reach a fresh EVA; RAM-boot
  tooling should gate the upload on that transition. (*measured*)
- **Stale RAM overlay.** RAM keeps much of its content across a warm reset, so
  a stale fstools RAM overlay broke subsequent boots. The RAM recovery image
  writes `0xdeadc0de` where fstools looks for the overlay, forcing a clean one.
  (*measured*)
- **Intermittent all-LEDs-off hang** after an *accepted* upload: ~2 of 9 boots,
  same bytes boot on retry. Cause not identified; tracked separately.
  (*measured*)
- EVA cannot read UBI (stock's kernel mounts its own rootfs), so the kernel it
  loads must be self-contained enough to reach a rootfs some other way.
- EVA loads the kernel FIT from slot `fit<N>`, with `N = linux_fs_start`
  (OpenWrt uses slot 0).

---

## 7. Source pointers

- `scripts/avm-fit.py` — writes an AVM FIT (`0xfeed000d`) in AVM property order;
  `eva` subcommand builds the RAM image (kernel next to root squashfs).
- `scripts/flashing/eva_ramboot.py` — EVA RAM upload; `--ram-base` / `--ram-size`.
- `target/linux/qualcommax/files/arch/arm64/boot/dts/qcom/ipq5018-fritzpowerline-1240ax.dts`
  — the `rootfs@43000000` phram node and `avm,kernel-args`.
- Stock/base locations for the legacy ath79 path (context, §3.2):
  `target/linux/generic/files/drivers/mtd/mtdsplit/mtdsplit_eva.c` and the
  `kernel-bin | append-dtb | lzma | eva-image` recipe under
  `target/linux/ath79/image/`.
- The patch *qualcommax: add AVM FRITZ!Powerline 1240 AX* and the fleetwrt
  `fritz1240ax/NOTES.md` bring-up log are the primary records behind the
  measurements above.
