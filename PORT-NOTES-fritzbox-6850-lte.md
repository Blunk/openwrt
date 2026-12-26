# AVM FRITZ!Box 6850 LTE — porting notes & hardware reference

Working branch: `fritz-box-6850-lte`. Dev/status doc — **drop before upstreaming.**
All hardware facts below are either read off the running board (OpenWrt booted in
RAM) or taken from AVM's GPL source drop (`osp.avm.de`, `Fritz_Box_HW262-*.dts`).
Only GPL sources are used; AVM proprietary binaries are never reverse-engineered.

## Status (2026-12-26)

**OpenWrt installs to NAND and boots persistently.** Verified boot chain:
EVA → our second-stage U-Boot (NAND `uboot0`) → `nandboot` (`ubi read kernel`)
→ `bootm` → Linux, root on ubifs overlay. SNAPSHOT r39594+3, kernel 6.18.68,
`board_name = avm,fritzbox-6850-lte`.

| Subsystem | State |
|-----------|-------|
| Boot (EVA → U-Boot → TFTP → initramfs) | ✅ works |
| **Persistent install (sysupgrade to NAND, boots standalone)** | ✅ works |
| **NAND storage reclaimed** | ✅ full 512 MiB in UBI; `rootfs_data` 458 MiB |
| CPU / RAM | ✅ 4× Cortex-A7, 512 MB RAM |
| NAND | ✅ detected, 512 MiB, fully partitioned into UBI |
| Ethernet switch (QCA8075, lan1–4) | ✅ works |
| WiFi (2× QCA4019) | ✅ works (pre-cal extracted from urlader; both radios up) |
| LTE modem (Fibocom NL668) | ⚠️ USB2 controller enabled + GPIOs exported, but modem still does not enumerate (see below) |

## Corrections to the initial commit (0c1fa84)

The first commit's message/assumptions were wrong on two counts — both confirmed
against real hardware and AVM's GPL DTS:

| Field | Was stated | Actual |
|-------|-----------|--------|
| RAM | 128 MB | **512 MB** (`MemTotal 504760 kB`) |
| NAND | 128 MB | **512 MiB** (SLC, 256 KiB erase, 4096 page) |

(An earlier revision of these notes also "corrected" the console UART to gpio60/61.
That was a misread of AVM's SoC dtsi default: the HW262 **board** DTS overrides the
serial pins back to **gpio16/17** and uses gpio60 as a NAND `qpic_pad7`. The console is
gpio16/17 — the original assumption was right. See the serial-console note below.)

## Hardware reference

- **SoC**: Qualcomm IPQ4019 ("Dakota"), 4× Cortex-A7. (BGA, marking `IPQ4019 0VV
  NK239DPX`.) AVM hardware id **HW262**.
- **RAM**: 512 MB (EVA `GETENV memsize = 0x20000000`, 0x80000000–0xA0000000).
- **NAND**: 512 MiB SLC. Only the first **128 MiB** is partitioned — AVM's own GPL
  DTS stops `ubi` at `reg = <0x1300000 0x6D00000>` (ends at 0x8000000 = 128 MiB),
  commenting *"Partitionen werden vom Urlader eingetragen"* (the urlader manages
  the chip dynamically; EVA `GETENV` mtd values differ from the DTS). The upper
  ~384 MiB is unmapped — reclaimable for a larger `ubi`, pending a check of what
  EVA keeps there (modem fw / recovery?).
- **Ethernet**: QCA8075 5-port Gigabit PHY (marking `QCA8075 0VV PU329TBP`), wired
  as 4× LAN. PSGMII (`qcom,ess-interface-select = TCSR_ESS_PSGMII`), MDIO@90000,
  PHYs at addresses 0–3, 4× gmac (eth0–3). No GPIO PHY reset (power-on reset only).
  gmac2/gmac3 `macname = usb_board_mac / usb_rndis_mac` in AVM's DTS.
- **WiFi**: 2× QCA4019 integrated (`a000000.wifi` 2.4 GHz, `a800000.wifi` 5 GHz),
  ath10k-ct firmware `10.4b-ct-4019-fW-14`. DTS cal-variant `AVM-FRITZBox-6850-LTE`
  (ath10k truncates it to `AVM-FRITZBox-68` in log messages — cosmetic). No 6850
  entry exists in `board-2.bin`, but that is not needed: a valid pre-cal makes
  ath10k match a board entry by `bmi-board-id` (0:20 / 0:21, same crc as the 7530)
  and take per-device calibration from the pre-cal file.
- **LTE modem**: Fibocom **NL668-EAU** on USB (module marking `…C-FOB-NL668-EAU`).
  Control via AVM `wwan` node (`avm,gpio-aggregator`):
  `gpio9 = wwan_power`, `gpio10 = wwan_reset`, `gpio11 = wwan_disable`,
  `gpio31 = wwan_vctrl` (all active-high).
- **DECT**: Dialog **SC14448** baseband (marking `SC14448 B96R101QNC`, 2023) in its
  own RF can, with a 5-pad test header below it. Telephony/PCM-link on gpio20–27.
- **Serial console**: `blsp1_uart1` (`serial@78af000`, ttyMSM0) on **gpio16 (TX) /
  gpio17 (RX)**, 115200 8N1, 3.3 V — the standard ipq40xx console, identical to the
  fritzbox-7530. AVM's SoC dtsi defaults the serial pins to gpio60/61, but the HW262
  board DTS overrides them to gpio16/17 and uses gpio60 as a NAND (`qpic_pad7`) pad, so
  the header is on gpio16/17. The DTS now pins it explicitly (`stdout-path =
  "serial0:115200n8"`, `serial0 = &blsp1_uart1`); verified on-box (`/proc/consoles`
  shows `ttyMSM0 … (EC p)`, the active/preferred console). The 2nd UART
  (`serial@78b0000`) stays disabled. Physical header not yet located; no serial attached
  so far, but the config is correct and ready for an adapter on gpio16/17.
- **LEDs** (active-low): 32 red:info, 33 green:info, 34 wlan, 35 fon, 39 power,
  45 connect. **Buttons** (active-low): 41 connect/WPS, 42 wlan, 43 dect/fon.
  **USB power enable**: gpio49 (active-high). **PHY/DECT**: gpio40 dect_reset.
- **MACs**: device MAC from urlader `maca` (`d4:24:dd:b7:cc:56`). Note U-Boot used a
  fallback MAC `00:03:7f:ba:db:ad` (Atheros default) during TFTP — cosmetic.

### Real MTD layout (Linux, from our DTS)

```
mtd0  SBL1       0x00080000     mtd6  urlader1   0x00040000
mtd1  MIBIB      0x00080000     mtd7  nand-tffs  0x00840000
mtd2  QSEE       0x00080000     mtd8  uboot0     0x00400000
mtd3  CDT        0x00040000     mtd9  uboot1     0x00400000
mtd4  QSEE_B     0x00080000     mtd10 ubi        0x1ed00000 (493 MiB, OpenWrt kernel+rootfs+overlay)
mtd5  urlader0   0x00040000
```
NB: the Linux `uboot0`/`uboot1` partitions are the same NAND region the U-Boot
package's mtdparts calls `kernel`/`reserved-kernel` (both at `0xB00000`/`0xF00000`);
our second-stage U-Boot lives there, written by `mtd write uboot0`/`uboot1`. `ubi`
starts at `0x1300000` and fills the chip. The U-Boot `nandboot` reads the `ubi`
volume named `kernel` (a FIT) and `bootm`s it — see the resolution section for the
malloc fix that made that read work at this geometry.

## First-flash procedure (RAM, non-destructive)

Driver: `flash6850.py` (scratchpad). Two stages, both on **192.168.178.0/24** over
the host's `enp6s0` (host `192.168.178.10`, box `192.168.178.1`) so nothing
collides with a `192.168.1.0/24` LAN. All RAM — a power-cycle returns to stock.

1. **EVA** ram-loads our U-Boot: FTP `adam2/adam2` @ 192.168.178.1, `MEDIA SDRAM`,
   `STOR` at offset `0x88600000` (matches OpenWrt `eva_ramboot.py --offset`).
2. **U-Boot** (this branch's `uboot-fritz6850.bin`) comes up on 192.168.178.1 and
   TFTPs `FRITZ6850.bin` (the initramfs) from 192.168.178.10, then `bootm`.

**Gotcha that cost us a day:** the host **firewalld** silently drops the box's
inbound TFTP (UDP:69) — ARP passes, the UDP request does not. `flash6850.py` now
puts `enp6s0` in firewalld's `trusted` zone for the flash. Everything on the box
side (EVA ramboot, U-Boot, ethernet, ARP, TFTP) was correct all along.

U-Boot env: `ipaddr=192.168.178.1`, `serverip=192.168.178.10` (set in
`fritz6850.h`, overriding the chunkeey `ipq40xx_cdp.h` 192.168.1.x defaults which
would clash with a typical gateway). `fritzboot` is TFTP-first for the install
build; the persistent NAND U-Boot should prefer `nandboot`.

## U-Boot port (this commit)

Added a `fritz6850` variant to `package/boot/uboot-fritz4040` (chunkeey
FritzBox-4040-UBOOT, the IPQ4019 2nd-stage U-Boot):
- `patches/110-add-fritz6850-lte.patch`: `include/configs/fritz6850.h`,
  `fritz/fritz6850.dts`, a `fritz6850` line in `boards.cfg`.
- `Makefile`: `U-Boot/fritz6850` (`BUILD_DEVICES avm_fritzbox-6850-lte`) + added to
  `UBOOT_TARGETS`.
- `CONFIG_AVM_MACHTYPE_OVERRIDE = DK04_1_C1` (4-port QCA8075 BGA) — turned out
  unneeded (eth worked without it) but harmless; revisit.

## TODO

1. ~~**WiFi calibration**~~ ✅ done. The caldata hotplug now extracts pre-cal from
   `urlader` at the 6850's own offsets — TFFS entry `0x207` (2.4 GHz) at `0x38000`,
   `0x208` (5 GHz) at `0x39000` (the 7530's `0x3C000`/`0x3C800`/`0x3D000` were wrong
   for this board and left 0-byte files). `-i 1 -l 12064` is unchanged (same QCA4019
   pre-cal size). Verified end to end: both radios probe (`cal pre-cal-file`) and an
   AP beacons on 2.4 and 5 GHz. No `board-2.bin` change needed (see WiFi note above).
2. **LTE modem power-on** — still not enumerating. Progress and findings (2026-12-26):
   - **USB2 controller enabled.** IPQ4019 has two USB controllers; the dtsi only had
     `&usb3` on. AVM's own dtsi enables **both** `usb2` + `usb3` (+ both HS phys, single
     `tcsr@194b000` host-mode). The NL668 is USB 2.0, so it must be on `usb2`. Enabled
     `&usb2`/`&usb2_hs_phy` → a third USB bus (bus 3, HS) now registers. Both dwc3
     controllers bind cleanly (`6000000.usb`, `8a00000.usb`), 3 root hubs poll.
   - **wwan GPIOs → `gpio-export`.** AVM's `avm,wwan` is just the upstream
     `gpio-aggregator` (forwarder, no in-kernel sequence) — a proprietary AVM userspace
     daemon drives the power-on. Replaced the static hogs with a `gpio-export` node so
     `/sys/class/gpio/wwan_{power,vctrl,disable,reset}` are userspace-controllable.
     Initial state = power 1, vctrl 1, disable 0, reset 0 (= AVM "enabled, out of reset").
   - **Still no enumeration.** With the controllers up, swept all 8 power/vctrl/disable
     combinations, each with a 1 s reset pulse, plus a clean "apply VBAT, reset
     deasserted, wait 40 s" test. **Zero USB connect events on any bus.** `gpio49`
     (usb-power) is high. So the modem never presents on USB regardless of these lines.
   - **Blocked on the exact power-on sequence**, which is in AVM's non-GPL userspace and
     not in the GPL DTS/driver. The NL668-EAU/MDM9x07 likely needs a dedicated PWRKEY
     pulse (none of the four AVM lines is obviously a PWRKEY), or a precise timing AVM's
     daemon performs. Two datasheet sources (richardsonrfpd, manualmachine) returned 403.
   - **To finish, hardware access is likely required:** a serial console (gpio16/17,
     115200 8N1, 3.3 V — now configured) to watch AVM stock firmware bring the modem up and capture the real GPIO
     sequence/timing, and/or a multimeter to confirm VBAT actually reaches the module when
     `wwan_power=1`. Alternatively, the NL668 hardware design guide's PWRKEY section.
3. ~~**Reclaim NAND** — grow `ubi` toward 512 MiB.~~ ✅ done (full chip in UBI,
   `rootfs_data` 458 MiB).
4. ~~**Persistent install** — reconcile MTD vs U-Boot layout, then `sysupgrade`.~~
   ✅ done (boots standalone from NAND; see resolution section above).
5. ~~Fix the Linux DTS console pinmux.~~ ✅ no fix needed — it was already correct
   (gpio16/17, `blsp1_uart1`/ttyMSM0, same as the 7530). The earlier "gpio60/61"
   belief was a misread of AVM's dtsi default (the board overrides it to gpio16/17).
   Added an explicit `stdout-path = "serial0:115200n8"` + `serial0` alias to pin the
   console/baud deterministically; verified `ttyMSM0` is the active console on-box.

## Persistent NAND boot: root cause + fix (2026-12-26, resolved)

Storage reclaim: DTS `ubi` grows to the full chip (`reg = <0x1300000 0x1ed00000>`;
U-Boot `MTDPARTS_DEFAULT` `ubi` = `504832k` to match). UBI attaches at 493 MiB,
1970 good PEBs. `sysupgrade` writes volumes `kernel` (dynamic, 16 LEBs =
`0x3e0000`), `rootfs`, `rootfs_data` (458 MiB), `provisioning`.

The persistent boot first failed in U-Boot `nandboot`: `ubi part ubi` succeeded
but `ubi read 0x85000000 kernel` failed and the box fell into the `tftpboot`
recovery loop. Diagnosed without serial via a network-probe U-Boot that pings a
different marker IP per boot sub-step (`.101` before `ubi part`, `.102` before a
4 KiB `ubi read`, `.103` before the full read, `.104` before `bootm`), with **no
TFTP server running** so a failure parks the box at the last-reached marker:

- v1/v2 (bare and sized full read): parked at `.102` → read fails.
- v3 (4 KiB read, then full read): parked at **`.103`** → the 4 KiB read of LEB 0
  **succeeds** (volume found, first LEB fine); only the full-LEB read fails.

**Root cause — U-Boot malloc exhaustion, geometry-specific.** In the old
`common/cmd_ubi.c`, `ubi_volume_read` does `malloc(vol->usable_leb_size)` = one
full LEB. On the 6850 the erase block is 256 KiB → LEB 248 KiB. UBI attach also
pins two `vmalloc`'d `peb_size` (256 KiB) buffers (`peb_buf1`/`peb_buf2`) for the
whole session. The stock arena is only `CONFIG_SYS_MALLOC_LEN = CONFIG_ENV_SIZE_MAX
+ 256 KiB = 512 KiB`, so after attach there is no room for the 248 KiB LEB buffer
→ `malloc` returns NULL → "NO MEM" → read fails. The 4 KiB probe only needed
`malloc(4 KiB)`, which fit — hence `.102` passed but `.103` didn't. This is why
only the 512 MiB 6850 hit it: the 128 MiB fritz boards have 128 KiB erase blocks,
so attach pins 256 KiB and the LEB buffer is 124 KiB — it all fits in 512 KiB.

**Fix:** bump the heap in `include/configs/fritz6850.h`:
`#define CONFIG_SYS_MALLOC_LEN (CONFIG_ENV_SIZE_MAX + (4 << 20))`. With that,
`nandboot=ubi part ubi && ubi read 0x85000000 kernel && bootm 0x85000000` boots
Linux from NAND (confirmed: box comes up on the installed-squashfs LAN IP).

**Fallback considered, not needed (noted for the future):** a raw-kernel path —
carve a raw `kernel` MTD partition, `nand read` the FIT directly (no UBI in
U-Boot), teaching sysupgrade to write the FIT raw. Bulletproof but diverges from
the upstream 7530 pattern and needs custom sysupgrade/bad-block handling. The
malloc fix keeps us on the clean 7530-style UBI path, so the raw path stays
unimplemented.
