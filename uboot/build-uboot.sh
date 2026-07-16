#!/bin/bash
# Build U-Boot for the EMG8 / C-more CM5 panel (i.MX6ULL). Produces a single
# DCD image (u-boot-boot.imx) that the i.MX6ULL boot ROM loads straight from the
# SD card's raw sectors — DDR init lives in the image header, no separate SPL.
#
# The mainline mx6ull_14x14_evk DDR config happens to match this board's Micron
# DDR3L, so no custom DCD is needed (a clean SDP download is proof the timings fit).
#
# Run in Docker (keeps the host clean; the build tree is Linux-only anyway):
#   docker run --rm -v "$PWD/uboot":/work debian:bookworm bash /work/build-uboot.sh
# Output: /work/u-boot-boot.imx
#
# Config highlights:
#   - usdhc1 forced non-removable/broken-cd so `mmc 0` always inits (captive SD)
#   - fastboot + UUU support (for the one-time SDP bring-up over USB)
#   - bootcmd fatloads zImage / imx6ull-14x14-evk.dtb / uRamdisk from FAT and boots
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  build-essential gcc-arm-linux-gnueabihf make bison flex libssl-dev bc git ca-certificates \
  python3 python3-setuptools swig libgnutls28-dev device-tree-compiler pkg-config

mkdir -p /build && cd /build
git clone --depth 1 --branch v2024.04 https://github.com/u-boot/u-boot.git ub
cd ub
export CROSS_COMPILE=arm-linux-gnueabihf-

# SD slot as non-removable/broken-cd so mmc 0 always inits
cat >> arch/arm/dts/imx6ull-14x14-evk.dts <<'DTS'

&usdhc1 {
	/delete-property/ cd-gpios;
	non-removable;
	broken-cd;
	status = "okay";
};
DTS

make mx6ull_14x14_evk_defconfig
cat >> .config <<'FRAG'
CONFIG_USB=y
CONFIG_USB_GADGET=y
CONFIG_USB_GADGET_MANUFACTURER="MACHMI"
CONFIG_USB_GADGET_VENDOR_NUM=0x0525
CONFIG_USB_GADGET_PRODUCT_NUM=0xa4a5
CONFIG_CI_UDC=y
CONFIG_USB_GADGET_DOWNLOAD=y
CONFIG_FASTBOOT=y
CONFIG_FASTBOOT_BUF_ADDR=0x8a000000
CONFIG_FASTBOOT_BUF_SIZE=0x04000000
CONFIG_USB_FUNCTION_FASTBOOT=y
CONFIG_CMD_FASTBOOT=y
CONFIG_FASTBOOT_UUU_SUPPORT=y
CONFIG_CMD_MMC=y
CONFIG_CMD_FAT=y
CONFIG_CMD_EXT4=y
CONFIG_HUSH_PARSER=y
CONFIG_USE_BOOTARGS=y
CONFIG_BOOTARGS="console=ttymxc0,115200 rdinit=/sbin/init"
CONFIG_USE_BOOTCOMMAND=y
CONFIG_BOOTCOMMAND="mmc dev 0 && fatload mmc 0:1 0x80800000 zImage && fatload mmc 0:1 0x83000000 imx6ull-14x14-evk.dtb && fatload mmc 0:1 0x84000000 uRamdisk && echo BOOTING_LINUX && bootz 0x80800000 0x84000000 0x83000000 ; echo SD_BOOT_FAILED_FASTBOOT_FALLBACK ; fastboot usb 0"
CONFIG_BOOTDELAY=0
FRAG
make olddefconfig
make -j"$(nproc)"
ls -la u-boot-dtb.imx
cp -v u-boot-dtb.imx /work/u-boot-boot.imx
echo "BUILD_COMPLETE -> /work/u-boot-boot.imx"
