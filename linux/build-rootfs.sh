#!/bin/bash
# Build the MACHMI Linux image (kernel 6.6.32 + Buildroot rootfs) for the EMG8 /
# C-more CM5 panel (i.MX6ULL). Cross-builds in Docker.
#
#   docker volume create machmi-br     # build tree lives in a named volume (see note)
#   docker run --rm -v machmi-br:/build -v "$PWD/linux":/work debian:bookworm bash /work/build-rootfs.sh
#
# Outputs to /work: zImage, rootfs.cpio.gz (-> wrap as uRamdisk), imx6ull-14x14-evk.dtb.
#
# WHY A NAMED VOLUME, NOT A BIND MOUNT: on a case-insensitive host filesystem
# (e.g. macOS default) Buildroot corrupts files that differ only in case (spl/SPL,
# some kernel headers). Build inside a Docker named volume to avoid it.
#
# ==> BEFORE YOU SHIP THIS: change ROOT_PASSWD and drop in YOUR OWN ssh key below. <==
set -e
export DEBIAN_FRONTEND=noninteractive
echo "=== host build deps ==="
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  build-essential git wget cpio unzip rsync bc python3 file libncurses-dev libssl-dev \
  ca-certificates gcc g++ make patch perl tar gzip bzip2 xz-utils sed gawk mtools dosfstools dropbear-bin

id builder >/dev/null 2>&1 || useradd -m builder     # Buildroot refuses to run as root
mkdir -p /build && chown builder:builder /build

echo "=== clone buildroot 2024.02.x ==="
cd /build
[ -d buildroot ] || git clone --depth 1 --branch 2024.02.x https://github.com/buildroot/buildroot.git
cd buildroot

echo "=== board overlay + init scripts ==="
BRD=board/machmi
mkdir -p "$BRD/overlay/root/.ssh" "$BRD/overlay/etc/init.d" "$BRD/overlay/etc/dropbear"

# ---- SSH: passwordless root login. REPLACE this with YOUR OWN public key. ----
cat > "$BRD/overlay/root/.ssh/authorized_keys" <<'AK'
# ssh-ed25519 AAAA...PUT-YOUR-OWN-PUBLIC-KEY-HERE... you@host
AK
chmod 700 "$BRD/overlay/root/.ssh"; chmod 600 "$BRD/overlay/root/.ssh/authorized_keys"

# pre-generate dropbear host keys so first boot doesn't stall on keygen (RAM rootfs)
dropbearkey -t rsa     -f "$BRD/overlay/etc/dropbear/dropbear_rsa_host_key"     >/dev/null 2>&1 || true
dropbearkey -t ecdsa   -f "$BRD/overlay/etc/dropbear/dropbear_ecdsa_host_key"   >/dev/null 2>&1 || true
dropbearkey -t ed25519 -f "$BRD/overlay/etc/dropbear/dropbear_ed25519_host_key" >/dev/null 2>&1 || true

# --- mount devtmpfs so /dev has ALL nodes (mtd*, mem, fb0, input) — an initramfs
#     doesn't auto-mount it ---
cat > "$BRD/overlay/etc/init.d/S00devtmpfs" <<'DEV'
#!/bin/sh
case "$1" in start)
  mount -t devtmpfs devtmpfs /dev 2>/dev/null
  mkdir -p /dev/pts; mount -t devpts devpts /dev/pts 2>/dev/null
  mount -t proc proc /proc 2>/dev/null
  mount -t sysfs sysfs /sys 2>/dev/null ;;
esac; exit 0
DEV
chmod 755 "$BRD/overlay/etc/init.d/S00devtmpfs"

# --- DEBUG ONLY: no-auth telnet + a USB-ethernet gadget for headless bring-up.
#     REMOVE FOR PRODUCTION (root shell with no password over the network). ---
cat > "$BRD/overlay/etc/init.d/S49debug" <<'DBG'
#!/bin/sh
case "$1" in start)
  ip link set usb0 up 2>/dev/null; ip addr add 10.55.0.2/24 dev usb0 2>/dev/null
  /usr/sbin/telnetd -l /bin/sh 2>/dev/null & ;;
esac; exit 0
DBG
chmod 755 "$BRD/overlay/etc/init.d/S49debug"

# --- Ethernet: DHCP by default. For a fixed IP + STABLE MAC (recommended — the
#     SoC fuses are blank so the kernel picks a RANDOM MAC each boot, which churns
#     upstream ARP), uncomment and edit the static block. Give EVERY panel a UNIQUE
#     MAC + IP. ---
cat > "$BRD/overlay/etc/init.d/S45eth0" <<'ETH'
#!/bin/sh
IFACE=eth0
case "$1" in
  start)
    for i in $(seq 1 15); do ip link show "$IFACE" >/dev/null 2>&1 && break; sleep 1; done
    # --- STATIC (recommended for a fixed panel) — edit + uncomment, unique per panel:
    # MAC=02:00:00:AA:BB:CC; IP=192.168.1.50/24; GW=192.168.1.1
    # ip link set "$IFACE" down 2>/dev/null
    # ip link set "$IFACE" address "$MAC" 2>/dev/null
    # ip link set "$IFACE" up 2>/dev/null
    # ip addr add "$IP" dev "$IFACE" 2>/dev/null
    # ip route replace default via "$GW" dev "$IFACE" 2>/dev/null
    # --- DHCP (default): ---
    ip link set "$IFACE" up 2>/dev/null
    udhcpc -i "$IFACE" -b -q 2>/dev/null &
    ;;
  stop) ip link set "$IFACE" down 2>/dev/null ;;
esac
exit 0
ETH
chmod 755 "$BRD/overlay/etc/init.d/S45eth0"

# --- Auto-start the HMI on the framebuffer at boot. Put your app at /root/hmi
#     (the image/bake-image.sh tool injects it). ---
cat > "$BRD/overlay/etc/init.d/S99hmi" <<'HMIS'
#!/bin/sh
case "$1" in start)
  for i in $(seq 1 10); do [ -e /dev/fb0 ] && [ -e /dev/input/event1 ] && break; sleep 1; done
  [ -x /root/hmi ] || exit 0
  setsid /root/hmi </dev/null >/tmp/hmi.log 2>&1 & ;;
  stop) kill "$(pidof hmi 2>/dev/null)" 2>/dev/null ;;
esac
exit 0
HMIS
chmod 755 "$BRD/overlay/etc/init.d/S99hmi"

# kernel config fragment: USB gadget (for SDP bring-up) + devmem + gpio/i2c sysfs
cat > "$BRD/linux-extra.config" <<'KCFG'
CONFIG_USB_GADGET=y
CONFIG_USB_CHIPIDEA=y
CONFIG_USB_CHIPIDEA_UDC=y
CONFIG_USB_CHIPIDEA_HOST=y
CONFIG_USB_ETH=y
CONFIG_USB_ETH_RNDIS=y
CONFIG_DEVMEM=y
# CONFIG_STRICT_DEVMEM is not set
CONFIG_GPIO_SYSFS=y
CONFIG_I2C_CHARDEV=y
CONFIG_I2C_IMX=y
# CONFIG_MODULE_SIG is not set
KCFG

cat > "$BRD/busybox.fragment" <<'BB'
CONFIG_TELNETD=y
CONFIG_FEATURE_TELNETD_STANDALONE=y
BB

echo "=== defconfig ==="
cat > configs/machmi_defconfig <<'DEF'
BR2_arm=y
BR2_cortex_a7=y
BR2_ARM_FPU_NEON_VFPV4=y
BR2_TOOLCHAIN_EXTERNAL=y
BR2_TOOLCHAIN_EXTERNAL_BOOTLIN=y
BR2_TOOLCHAIN_EXTERNAL_BOOTLIN_ARMV7_EABIHF_GLIBC_STABLE=y
BR2_TARGET_GENERIC_HOSTNAME="machmi"
BR2_TARGET_GENERIC_ISSUE="MACHMI panel (i.MX6ULL)"
BR2_TARGET_GENERIC_ROOT_PASSWD="CHANGE_ME"
BR2_TARGET_GENERIC_GETTY_PORT="ttymxc0"
BR2_ROOTFS_OVERLAY="board/machmi/overlay"
BR2_LINUX_KERNEL=y
BR2_LINUX_KERNEL_CUSTOM_VERSION=y
BR2_LINUX_KERNEL_CUSTOM_VERSION_VALUE="6.6.32"
BR2_LINUX_KERNEL_DEFCONFIG="imx_v6_v7"
BR2_LINUX_KERNEL_CONFIG_FRAGMENT_FILES="board/machmi/linux-extra.config"
BR2_LINUX_KERNEL_ZIMAGE=y
BR2_LINUX_KERNEL_DTS_SUPPORT=y
BR2_LINUX_KERNEL_INTREE_DTS_NAME="nxp/imx/imx6ull-14x14-evk"
BR2_PACKAGE_DROPBEAR=y
BR2_PACKAGE_HAVEGED=y
BR2_PACKAGE_ETHTOOL=y
BR2_PACKAGE_I2C_TOOLS=y
BR2_PACKAGE_MTD=y
BR2_PACKAGE_MTD_UTILS=y
BR2_PACKAGE_BUSYBOX_CONFIG_FRAGMENT_FILES="board/machmi/busybox.fragment"
BR2_TARGET_ROOTFS_CPIO=y
BR2_TARGET_ROOTFS_CPIO_GZIP=y
DEF

# Drop our board DTS in so it builds alongside the in-tree EVK dts. Copy
# device-tree/imx6ull-emg8.dts into the kernel and point INTREE_DTS_NAME at it,
# OR build the DTB separately (see README) and just copy it onto the SD FAT.

chown -R builder:builder /build
echo "=== configure ==="
su builder -c "cd /build/buildroot && make machmi_defconfig"

# --- Patch gpmi-nand to force 8-bit BCH ECC. Mainline ignores nand-ecc-strength
#     and guesses 'legacy max-fit' (18-bit) for small OOB, which cannot read this
#     board's stock NAND (real geometry: 8-bit BCH / 512, from its FCB). ---
su builder -c "cd /build/buildroot && make linux-extract >/dev/null 2>&1 || true"
GPMI=$(ls /build/buildroot/output/build/linux-*/drivers/mtd/nand/raw/gpmi-nand/gpmi-nand.c 2>/dev/null | head -1)
if [ -n "$GPMI" ]; then
  sed -i 's|geo->ecc_strength = get_ecc_strength(this);|geo->ecc_strength = 8; /* stock NAND: 8-bit BCH */|' "$GPMI"
  echo "GPMI patch: $(grep -c 'geo->ecc_strength = 8;' "$GPMI") site(s)"
  chown -R builder:builder /build/buildroot/output 2>/dev/null || true
fi
su builder -c "cd /build/buildroot && make linux-rebuild && make -j\"\$(nproc)\""

echo "=== collect artifacts ==="
cp -v output/images/zImage /work/
cp -v output/images/rootfs.cpio.gz /work/
DTB=$(ls output/images/*imx6ull*evk*.dtb 2>/dev/null | head -1)
[ -n "$DTB" ] && cp -v "$DTB" /work/imx6ull-14x14-evk.dtb
echo "BUILD_COMPLETE"
