#!/bin/bash
# Bake an HMI binary into the RAM rootfs and (re)wrap it as a bootable uRamdisk.
#
# The panel boots an initramfs (uRamdisk = rootfs.cpio.gz + a 64-byte U-Boot
# mkimage header), so the rootfs is RAM-only — nothing written at runtime survives
# a reboot. To make a new HMI build permanent you inject it into the cpio and
# re-wrap. The eth0 config + HMI autostart init scripts already live in the rootfs
# (see linux/build-rootfs.sh); this tool just swaps in the app binary.
#
#   docker run --rm -v "$PWD":/repo debian:bookworm bash /repo/image/bake-image.sh \
#       /repo/path/to/hmi   /repo/build/rootfs.cpio.gz
#
# Args: $1 = HMI binary (armv7)   $2 = base rootfs.cpio.gz (from build-rootfs.sh)
# Output (next to the base): rootfs.cpio.gz (updated) and uRamdisk.
set -e
HMI="${1:?usage: bake-image.sh <hmi-binary> <rootfs.cpio.gz>}"
BASE="${2:?usage: bake-image.sh <hmi-binary> <rootfs.cpio.gz>}"
OUTDIR="$(dirname "$BASE")"

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends cpio gzip u-boot-tools file >/dev/null

[ -f "$BASE" ] || { echo "missing base rootfs: $BASE"; exit 1; }
[ -x "$HMI" ]  || { echo "missing/one-executable HMI binary: $HMI"; exit 1; }

WORK=$(mktemp -d); ROOT="$WORK/root"; mkdir -p "$ROOT"
echo "=== unpack base rootfs ==="
( cd "$ROOT" && gzip -dc "$BASE" | cpio -idm --quiet )

echo "=== inject HMI -> /root/hmi ==="
install -D -m0755 "$HMI" "$ROOT/root/hmi"
md5sum "$ROOT/root/hmi"

echo "=== repack rootfs.cpio.gz ==="
( cd "$ROOT" && find . | cpio -o -H newc --quiet | gzip -9 ) > "$OUTDIR/rootfs.cpio.gz.new"
mv "$OUTDIR/rootfs.cpio.gz.new" "$OUTDIR/rootfs.cpio.gz"

echo "=== wrap as uRamdisk (mkimage) ==="
mkimage -A arm -O linux -T ramdisk -C gzip -n "MACHMI rootfs" \
        -d "$OUTDIR/rootfs.cpio.gz" "$OUTDIR/uRamdisk" >/dev/null

ls -la "$OUTDIR/rootfs.cpio.gz" "$OUTDIR/uRamdisk"
mkimage -l "$OUTDIR/uRamdisk"
rm -rf "$WORK"
echo "BAKE_COMPLETE -> $OUTDIR/uRamdisk"
