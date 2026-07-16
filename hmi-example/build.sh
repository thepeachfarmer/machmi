#!/bin/bash
# Cross-compile the example HMI (LVGL v9) for the panel (armv7 glibc), using the
# Bootlin cross-gcc from the Buildroot build (see linux/build-rootfs.sh). Fully
# offline once LVGL is fetched: clone LVGL v9 into ./lvgl next to this script.
#
#   git clone --depth 1 -b release/v9.1 https://github.com/lvgl/lvgl.git hmi-example/lvgl
#   docker run --rm -v machmi-br:/build -v "$PWD/hmi-example":/hmi debian:bookworm bash /hmi/build.sh
# Output: hmi-example/hmi   (bake into the image with image/bake-image.sh)
set -e
cd /hmi
CROSS=/build/buildroot/output/host/bin/arm-none-linux-gnueabihf-gcc
SYSROOT=/build/buildroot/output/host/arm-buildroot-linux-gnueabihf/sysroot
[ -x "$CROSS" ] || { echo "toolchain not found — run linux/build-rootfs.sh first"; exit 1; }
[ -f lvgl/lvgl.h ] || { echo "LVGL missing — clone it into hmi-example/lvgl (see header)"; exit 1; }

CFLAGS="--sysroot=$SYSROOT -I/hmi -I/hmi/lvgl -DLV_CONF_INCLUDE_SIMPLE -O2 -Wall -Wno-unused"

# lv_conf.h — fbdev + evdev + 32bpp + a couple fonts (generated once)
if [ ! -f lv_conf.h ]; then
  cp -f lvgl/lv_conf_template.h lv_conf.h
  sed -i '0,/#if 0/s//#if 1/' lv_conf.h
  set_opt(){ sed -i -E "s|#define[ \t]+$1([ \t]+).*|#define $1 $2|" lv_conf.h; }
  set_opt LV_COLOR_DEPTH 32
  set_opt LV_USE_LINUX_FBDEV 1
  set_opt LV_USE_EVDEV 1
  set_opt LV_FONT_MONTSERRAT_20 1
  set_opt LV_FONT_MONTSERRAT_28 1
  set_opt LV_MEM_SIZE "(256 * 1024U)"
  rm -f build/liblvgl.a
fi

mkdir -p build/obj
if [ ! -f build/liblvgl.a ]; then
  for f in $(find lvgl/src -name '*.c'); do
    o="build/obj/$(echo "$f" | tr '/.' '__').o"
    $CROSS $CFLAGS -c "$f" -o "$o"
  done
  ar rcs build/liblvgl.a build/obj/*.o
fi

$CROSS $CFLAGS -o hmi main.c build/liblvgl.a -lm -lpthread
echo "built: hmi"
