# How the MACHMI jailbreak was done

The reverse-engineering story behind this repo — how each piece of the AutomationDirect
C-more CM5 / Seedsware EMG8 (i.MX6ULL) was figured out. The fixes themselves live in
`device-tree/imx6ull-emg8.dts` and the build scripts; this is the "why".

## 1. Identify the hardware

The C-more CM5 is a rebadged **Seedsware/DMC EMG8**. The SoC is an **i.MX6ULL**
(single Cortex-A7, no GPU). Reading the stock firmware later confirmed it: strings like
`Seedsware EMG Platform iMX6ULL`, `Board: CM5-T7W`, and a Yocto/`fsl-community-bsp` U-Boot
2016.03 build path. Because it's an i.MX6ULL, the NXP boot ROM's USB **Serial Download
Protocol (SDP)** is available as a recovery/bring-up path.

## 2. Boot ROM, SDP, and the switch

- SDP enumerates as USB **VID `0x15A2` PID `0x0080`** (HID), driven by NXP's `uuu`.
- The board's boot-mode switch selects **SD-first/SDP** vs **internal NAND**. In the
  SD-first position the ROM **checks the SD slot before falling to serial download** — a
  non-bootable card makes it *hang* rather than present SDP, so you **remove the card to
  enter SDP**. A properly-bootable card boots standalone (the deploy path).
- **Flashing must be done from Linux** — the macOS/Windows HID driver claims the SDP
  device and libusb can't detach it.

## 3. U-Boot (DDR init from scratch)

We build mainline U-Boot for the `mx6ull_14x14_evk` target. Its DDR config (DCD header)
happens to match this board's Micron DDR3L — a clean 100% SDP download is proof the
timings are right, so no custom DCD was needed. We produce a single **DCD image**
(`u-boot-boot.imx`, DDR init in the header, no separate SPL) that the ROM loads straight
from the SD's raw sectors. We add fastboot/UUU support and a `bootcmd` that fatloads the
kernel/DTB/ramdisk from the FAT partition.

## 4. Storage: not eMMC — raw NAND

Every `mmc`/eMMC probe failed. The internal storage is **512 MB raw SLC NAND** on the
GPMI controller. Two consequences: the OS boots from **SD**, and reading the factory
firmware requires getting the NAND ECC right.

**The ECC crack:** the stock NAND is **8-bit BCH / 512-byte step**. Mainline `gpmi-nand`
*ignores* the `nand-ecc-strength` DT property and auto-guesses a "legacy max-fit" strength
(~18-bit) for small-OOB parts — which can't decode the stock pages. Patching the driver to
force `ecc_strength = 8` makes the NAND readable. From that dump we recovered
AutomationDirect's **real device tree** (a resync parser skips the one ECC-damaged page),
which handed us the true display timing, the LCD power/enable GPIOs, the PHY reset, and the
buzzer node.

## 5. Custom Linux (Buildroot)

Buildroot 2024.02.x, kernel **6.6.32**, `imx_v6_v7` defconfig (has mxsfb + panel-simple +
imx6ul-tsc + fec built in), Dropbear, a USB-ethernet gadget for headless bring-up, and
`mtd-utils`. Packaged as a **cpio.gz initramfs** wrapped with `mkimage` into `uRamdisk`.
Because it's a RAM rootfs, all config is baked into the image (see the init scripts in
`linux/build-rootfs.sh`).

## 6. Display — the white-screen crack

Symptom: backlight on, LCDIF running, all LCD pads muxed correctly… **white screen**. That
combination means the **panel power/enable rail isn't asserted** — not a timing or pinmux
bug. On this board:
- **LCD_POWER = GPIO5_IO08** (active-high; modeled as a fixed regulator, `regulator-always-on`)
- **disp/enable = GPIO5_IO09**

Both are **SNVS pads**, which on i.MX6ULL mux through `iomuxc_snvs` using the
`MX6ULL_PAD_SNVS_*` macros — *not* the regular IOMUXC. The panel itself is a 7" Innolux
**AT070TN92**, which `panel-simple` already knows (mode + RGB888), so a `compatible` swap +
the power rail is all it takes.

## 7. Touch

The SoC's built-in **resistive TSC** (`fsl,imx6ul-tsc`) on **ADC2**. Enable the node with
the EVK's tsc pinmux → `/dev/input/event1`.

## 8. Ethernet

`fec1` in **RMII**, single PHY (**TI DP83825**) at MDIO address 0. Two fixes:
1. The SoC must **drive the 50 MHz RMII ref clock out** to the PHY. Mainline clk init
   leaves `ENET1_REF_SEL` unset (so `GPR1.ENET1_TX_CLK_DIR=0`, no clock out, PHY dead on
   MDIO). Assigning the `ENET1_REF_125M` mux parent is the one that sets `TX_CLK_DIR`
   (despite the name it's the gated 50 MHz `enet1_ref`).
2. PHY reset is **active-low** (verified live — the factory flag *read* active-high, but
   that byte sat in the ECC-damaged NAND region and was wrong).

The DP83825 answers as generic clause-22, so the kernel's `genphy` driver drives it →
link 100/Full, DHCP + internet.

## 9. Buzzer — and the SD-card pin trap

The factory device tree has `buzzer { compatible="pwm-buzzer"; pwms=<&pwm2 ...>; }` — the
buzzer is **PWM2** on **GPIO1_IO09**. The EVK dts leaves `pwm2` disabled (why it's silent);
enabling it with the raw pinmux gives a `pwmchip`.

**But** GPIO1_IO09 is *also* listed in the EVK's `usdhc1` pin group. When `pwm2` claims the
pad, the whole SD pinctrl fails to apply and the mmc controller bails — **`mmcblk0`
disappears** (and on a cold boot, never appears). Fix: give `usdhc1` its own pin group
**without** GPIO1_IO09, plus `non-removable` (the SD is captive). Now buzzer and SD coexist.

## 10. Standalone SD boot

Write `u-boot-boot.imx` to the SD's **raw sector 2** (offset 1 KiB) — the ROM finds it and
boots it, no programmer. The MBR at sector 0 is preserved; the FAT partition starts at
sector 2048 (1 MiB), so there's no overlap. The kernel, DTB (named
`imx6ull-14x14-evk.dtb`), and `uRamdisk` live on that FAT partition and are loaded by
U-Boot's `bootcmd`. Power on → ROM → U-Boot (from raw SD) → Linux. No Pi, no SDP.

**Remote reboot:** the DT's `watchdog@21e4000` is disabled, so software `reboot` no-ops.
Poke **WDOG1** directly for an immediate SoC reset: `devmem 0x020bc000 16 0x0004`.

## Useful register bases (for `devmem` bring-up, `CONFIG_DEVMEM=y`)

`GPIO5 0x020AC000` · `IOMUXC 0x020E0000` · `IOMUXC_SNVS 0x02290000` ·
`LCDIF 0x021C8000` · `WDOG1 0x020BC000`
