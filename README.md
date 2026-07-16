# MACHMI — run your own Linux + HMI on AutomationDirect C-more CM5 panels

**MACHMI** is a custom firmware that turns an **AutomationDirect C-more CM5** touch
panel into an open Linux HMI you program yourself — booting **your own Buildroot Linux
+ an LVGL app from an SD card**, instead of AutomationDirect's C-more programming
software.

The C-more CM5 is a rebadged **Seedsware/DMC "EMG8"** panel built on the **NXP
i.MX6ULL**. This repo documents how to identify it, build a bootable image, and run
your own code on it.

> **The jailbreak is non-destructive.** MACHMI lives entirely on the SD card. The
> panel's factory firmware is left untouched on the internal NAND. A boot-mode switch
> selects which one runs — so it's a fully reversible **stock ⇄ MACHMI** toggle.

⚠️ **Disclaimer.** This is unofficial reverse-engineering for interoperability /
education. It is not affiliated with or endorsed by AutomationDirect, Seedsware, or
DMC. Running custom firmware on an industrial panel is at your own risk; you are
responsible for the safety of whatever it controls. No warranty.

---

## The panel (hardware)

| | |
|---|---|
| Product | AutomationDirect **C-more CM5-T7W** (= Seedsware/DMC **EMG8**) |
| SoC | **i.MX6ULL** (MCIMX6Y2CVM08AB), single Cortex-A7, **no GPU** |
| RAM | 512 MB DDR3L (Micron) |
| Storage | **512 MB raw SLC NAND** (ESMT F59L4G81 / MT29F4G08), 4K page, **8-bit BCH / 512 ECC** |
| Display | **Innolux AT070TN92**, 7" 800×480 RGB888 |
| Touch | SoC built-in **resistive TSC** (on ADC2) |
| Ethernet | `fec1` RMII, **TI DP83825** PHY |
| Buzzer | **PWM2** on GPIO1_IO09 |

No GPU → software-rendered **LVGL** is the right HMI toolkit (not a browser/Qt-WebEngine
stack). Other EMG variants exist (e.g. a 4.3" **CM5-T4W**) — same approach, different
display config in the device tree.

---

## The big idea: two firmwares, one switch

The panel has a **boot-mode switch** (labeled `SW2` on our unit) with two positions:

| Switch position | What boots |
|---|---|
| **"1M" (SD-first)** | boot ROM checks the **SD card first** → **MACHMI** (this firmware) |
| **normal / internal boot** | boots the **internal NAND** → the **factory C-more firmware** |

So to run MACHMI: **flip the switch to the SD-boot position, insert a prepared SD card,
power on.** To go back to stock: flip it the other way and power-cycle. Nothing is
overwritten — the two firmwares coexist (yours on the SD, the factory's on the NAND).

**Nothing is written to the panel.** Everything MACHMI is on the SD card. You do not
need a Raspberry Pi or any programmer to *run* it — only to build/recover (below).

### What "prepared SD card" means

The i.MX6ULL boot ROM needs a real bootloader at the raw SD offset — you can't just copy
files onto a FAT card. Two regions:

| Region | Contents | How |
|---|---|---|
| **Raw sector 2** (offset **1 KiB**) | `u-boot-boot.imx` (DCD image, DDR init in header, no SPL), ~447 KiB | `dd if=u-boot-boot.imx of=/dev/DISK bs=1024 seek=1 conv=fsync` (Linux). Preserves the MBR at sector 0; the FAT starts at sector 2048 (1 MiB), no overlap |
| **FAT partition** (from sector 2048) | `zImage`, `imx6ull-14x14-evk.dtb`, `uRamdisk` | copy the files onto the FAT volume |

The device tree **must** be on the FAT as `imx6ull-14x14-evk.dtb` — that's the name
U-Boot's `bootcmd` fatloads. Fastest way to clone panels: image a known-good card
(`dd if=/dev/DISK of=machmi-sd.img`) and `dd` it onto new cards.

---

## What works

- ✅ Custom Buildroot **Linux (kernel 6.6.32)** booting from SD, SSH (dropbear)
- ✅ **Display** — Innolux AT070TN92 800×480, PWM backlight, **LCD_POWER on GPIO5_IO08**
- ✅ **Resistive touch** — `/dev/input/event1`
- ✅ **On-panel Ethernet** — DP83825 PHY, link 100/Full, DHCP/static
- ✅ **Sound** — PWM2 buzzer
- ✅ **Standalone SD boot** — self-boots on power-up, no programmer needed
- ✅ **NAND read** — 8-bit BCH ECC handled (used to recover the factory device tree)

---

## Repo layout

```
device-tree/imx6ull-emg8.dts   the board device tree (overlay on the mainline i.MX6ULL EVK dts)
uboot/build-uboot.sh           builds u-boot-boot.imx (DCD image, boots straight off the SD)
linux/build-rootfs.sh          builds zImage + rootfs.cpio.gz (kernel 6.6.32, Buildroot, 8-bit NAND ECC patch)
image/bake-image.sh            injects your HMI binary into the rootfs and wraps uRamdisk
hmi-example/                   minimal LVGL app (proves fb + touch) — replace with your own
docs/the-jailbreak.md          the deeper reverse-engineering story (how each piece was cracked)
```

---

## Build the image

All cross-builds run in Docker (nothing to install on the host but Docker).

```sh
# 1) U-Boot -> uboot/u-boot-boot.imx
docker run --rm -v "$PWD/uboot":/work debian:bookworm bash /work/build-uboot.sh

# 2) Kernel + rootfs -> linux/{zImage,rootfs.cpio.gz,imx6ull-14x14-evk.dtb}
#    Build tree lives in a Docker NAMED VOLUME (case-insensitive host FS corrupts it otherwise)
docker volume create machmi-br
docker run --rm -v machmi-br:/build -v "$PWD/linux":/work debian:bookworm bash /work/build-rootfs.sh

# 3) (optional) build the device tree by itself after a DTS edit — no kernel rebuild needed
docker run --rm -v machmi-br:/build -v "$PWD/device-tree":/work debian:bookworm bash -c '
  apt-get update -qq && apt-get install -y -qq device-tree-compiler gcc >/dev/null
  K=/build/buildroot/output/build/linux-6.6.32; cd "$K"
  cp /work/imx6ull-emg8.dts arch/arm/boot/dts/nxp/imx/
  gcc -E -nostdinc -Iarch/arm/boot/dts -Iarch/arm/boot/dts/nxp/imx -Iinclude -undef \
     -D__DTS__ -x assembler-with-cpp arch/arm/boot/dts/nxp/imx/imx6ull-emg8.dts -o /tmp/e.pre.dts
  dtc -I dts -O dtb -o /work/imx6ull-emg8.dtb /tmp/e.pre.dts'
# copy device-tree/imx6ull-emg8.dtb onto the SD FAT AS imx6ull-14x14-evk.dtb

# 4) your HMI app (LVGL) -> hmi-example/hmi
git clone --depth 1 -b release/v9.1 https://github.com/lvgl/lvgl.git hmi-example/lvgl
docker run --rm -v machmi-br:/build -v "$PWD/hmi-example":/hmi debian:bookworm bash /hmi/build.sh

# 5) bake the app into the rootfs and wrap uRamdisk
docker run --rm -v "$PWD":/repo debian:bookworm bash /repo/image/bake-image.sh \
    /repo/hmi-example/hmi   /repo/linux/rootfs.cpio.gz
# -> linux/uRamdisk
```

Then write `u-boot-boot.imx` + `zImage` + the DTB (as `imx6ull-14x14-evk.dtb`) +
`uRamdisk` onto an SD per the layout above, flip the switch, and boot.

> **Before you ship:** edit `linux/build-rootfs.sh` — set `BR2_TARGET_GENERIC_ROOT_PASSWD`,
> drop in **your own** SSH public key, and give each panel a **unique MAC + IP** (the SoC
> fuses are blank, so the kernel picks a *random* MAC each boot unless you pin one).

---

## The rootfs is a RAM initramfs

`uRamdisk` = `rootfs.cpio.gz` + a 64-byte U-Boot header. It's an **initramfs loaded into
RAM every boot** — nothing written at runtime survives a reboot. So network config, the
HMI autostart (`/etc/init.d/S45eth0`, `S99hmi`), and the HMI binary are **baked into the
image**. To ship a new HMI build: rebuild it → `bake-image.sh` → write `uRamdisk` to the
SD FAT → reboot.

---

## First-time bring-up / recovery (needs a Linux host)

You only need this for the **first** bootloader load on a fresh unit (if it won't
self-boot the SD), for a new hardware variant, or to recover a corrupted card. It uses
the i.MX6ULL boot ROM's USB **Serial Download Protocol (SDP)** and NXP's `uuu`.

- SDP enumerates as USB **VID `0x15A2` PID `0x0080`** (HID).
- **Flash from Linux, not macOS/Windows** — macOS's HID driver claims the SDP device and
  libusb can't detach it.
- **Remove the SD to enter SDP** — the ROM checks the slot first; a non-bootable card
  makes it hang instead of presenting SDP.

```sh
# on a Linux host with uuu + fastboot, SD slot EMPTY, switch in SD/SDP position:
sudo uuu -v SDP: boot -f u-boot-boot.imx     # load U-Boot into RAM over USB
#   ...wait for `fastboot devices` to show the board...
# hot-insert the prepared SD, then:
sudo uuu FB: ucmd run bootcmd                # tell U-Boot to boot the SD
```

Once U-Boot is on the SD's raw sectors, the panel self-boots on power-up and you never
need SDP again (until/unless the card is wiped).

---

## Deploy & reboot over Ethernet (no programmer)

Once it's on your LAN, update it like any Linux box — with one quirk: **dropbear has no
sftp-server, so `scp` fails; use `cat`-over-ssh.**

```sh
# push a new HMI binary and restart it (runtime; re-bake + write the SD to persist)
cat hmi | ssh root@PANEL_IP 'cat > /root/hmi.new && \
   for p in $(pidof hmi); do kill $p; done; sleep 1; \
   mv /root/hmi.new /root/hmi && chmod +x /root/hmi && \
   setsid /root/hmi </dev/null >/tmp/hmi.log 2>&1 &'

# reboot: the device tree disables the watchdog node, so plain `reboot` is a no-op.
# Poke WDOG1 directly (immediate SoC reset -> self-boots the SD in ~15-20 s):
ssh root@PANEL_IP 'devmem 0x020bc000 16 0x0004'
```

A physical power-cycle does the same. `/dev/mem` is enabled (`CONFIG_DEVMEM=y`) for this
kind of live poking during bring-up.

---

## Hardware reference — the pieces that had to be cracked

Detail in [`docs/the-jailbreak.md`](docs/the-jailbreak.md); the fixes live in the DTS.

- **White screen even with backlight on / LCDIF running** = the panel **power/enable
  GPIO isn't asserted**, not a timing bug. Here: LCD_POWER = **GPIO5_IO08** (active-high
  regulator), disp/enable = **GPIO5_IO09**. On i.MX6ULL these SNVS pads mux via
  `iomuxc_snvs` (the `MX6ULL_PAD_SNVS_*` macros), *not* the regular IOMUXC.
- **Ethernet dead on MDIO** = the SoC wasn't driving the 50 MHz RMII ref clock. Select
  the `ENET1_REF_125M` mux parent (it's the one that sets `TX_CLK_DIR`). PHY reset is
  **active-low**. Generic c22 → the kernel's `genphy` driver handles the DP83825.
- **NAND unreadable** = mainline `gpmi-nand` ignores `nand-ecc-strength` and guesses
  18-bit ECC; the stock NAND is **8-bit BCH / 512**. `build-rootfs.sh` patches the driver
  to force 8-bit. (Reading the NAND is how the factory device tree — the real display
  timing, GPIOs, and buzzer node — was recovered.)
- **Enabling the buzzer killed the SD** = the buzzer pad **GPIO1_IO09** is *also* in the
  EVK's `usdhc1` pin group, so `pwm2` claiming it broke the SD pinctrl (no `mmcblk0`).
  Fix: give `usdhc1` a pin group **without** that pad + `non-removable`.

---

## Gotchas (don't re-learn these)

- **Flash SDP from Linux only** (macOS/Windows HID claims the device).
- **Remove the SD to enter SDP** (the ROM checks the slot first).
- **Build in a Docker named volume, not a bind mount** on a case-insensitive host FS.
- **`gpmi-nand` ignores `nand-ecc-strength`** — the driver patch is mandatory.
- **eth0 gets a random MAC each boot** (blank fuses) → pin a unique MAC per panel.
- **dropbear has no sftp-server** → transfer with `cat | ssh 'cat > file'`, not `scp`.
- **Plain `reboot` is a no-op** (watchdog node disabled) → `devmem 0x020bc000 16 0x0004`.
- **Never reboot mid-write**, and **verify a DTB/uRamdisk on the SD (md5) before rebooting.**

---

## Credits

Reverse-engineered from a stock C-more CM5-T7W. Stands on the shoulders of the mainline
Linux kernel, U-Boot, Buildroot, and LVGL — each under its own license (see `LICENSE`).
Contributions / other-model reports welcome.
