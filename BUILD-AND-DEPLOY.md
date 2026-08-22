# Building & deploying the HMI image — the whole workflow

> **Canonical copy: `the private cmore repo's BUILD-AND-DEPLOY.md`.** This is a mirror — edit the canonical first.

**The point:** anyone with the repo and Docker can build the HMI image and push it
to any panel over the network. You are not tied to one build machine.

This project runs a custom Linux + LVGL HMI on jailbroken AutomationDirect C-more
**CM5-T7W** panels (Seedsware EMG8, i.MX6ULL). Three ideas make it a fleet instead
of a one-off:

1. **One binary, many panels.** The HMI reads its identity — which PLC to talk to,
   the on-screen title, feature gates — from a text file on the SD card
   (`hmi-site.cfg`). The same compiled binary serves every panel.
2. **Compile → bake → deploy over the network.** No Raspberry Pi, no serial
   cable, no vendor software for updates. Build on any machine with Docker, then
   SSH the result to the running panel.
3. **The SD card is the only persistence.** The panel boots a RAM filesystem, so
   the FAT partition holds everything permanent: the `uRamdisk` (rootfs + HMI
   binary + baked network identity) and the editable `hmi-site.cfg`.

> Site-specific addresses, credentials, and per-panel identity are **not** in this
> public repo — they live in the operator's private deployment repo.

---

## A. Retarget a panel — no build needed (the common case)

To point a panel at a different PLC or rename it, edit one file over SSH:

```sh
ssh root@<panel-ip>
mount -t vfat /dev/mmcblk0p1 /mnt/sd
vi /mnt/sd/hmi-site.cfg
umount /mnt/sd ; sync
devmem 0x020bc000 16 0x0004     # reboot (`reboot` is a no-op — watchdog disabled)
```

`hmi-site.cfg` is plain `key=value`:

```
plc_ip=<plc-ip>
plc_port=502
plc_unit=1
site_title=<panel name shown in the header>
master_min_ver=<lowest PLC program version whose ladder implements master on/off>
```

Missing file → compiled-in fallback values, so an un-provisioned card still boots.

---

## B. Build the HMI binary (any machine with Docker)

The cross-compiler and LVGL live in a Docker named volume, so the build is
identical on Mac/Windows/Linux with Docker Desktop:

```sh
docker run --rm -v hmi-build:/build -v "$PWD/hmi":/hmi debian:bookworm \
    bash /hmi/build.sh
```

First run on a fresh machine builds the Buildroot toolchain into that volume
(`linux-scripts/build-buildroot.sh`, ~30-40 min, one time). App rebuilds after
that are seconds. On Windows use WSL/Docker Desktop, or the pure-Windows path in
`windows-scripts/` (Perl cpio tool + PowerShell SD writer).

---

## C. Bake the uRamdisk (binary + per-panel network identity)

```sh
docker run --rm -v "$PWD":/repo debian:bookworm \
    bash /repo/linux-scripts/bake-hmi-image.sh
```

The panel's own static IP + MAC are set in `bake-hmi-image.sh` (the `S45eth0`
block). **Every panel needs a unique IP and MAC** or two panels collide on the
LAN — so baking is per-panel.

> **Stale-image trap:** the checked-in `images/uRamdisk` is a snapshot, not the
> source of truth. Build from `hmi/` source; deploying a stale snapshot can roll a
> panel back.

---

## D. Deploy over the network (no card removal)

`hmi/deploy-eth0.sh` cats the binary over SSH (dropbear has no scp), swaps it,
relaunches; `--permanent` also re-bakes and writes the `uRamdisk` to the SD:

```sh
PANEL=<panel-ip> ./hmi/deploy-eth0.sh --permanent
```

For a kernel/rootfs change: push the baked `uRamdisk`, mount the FAT partition,
copy it on, **umount + remount + md5-verify before rebooting**, then the `devmem`
reset. Verify-before-reboot is not optional.

---

## E. New panel

1. Confirm the model is **CM5-T7W (7-inch)** — the EA9 series is a different CPU
   and won't boot this image.
2. Write a card (full-card master image, or raw U-Boot at 1 KiB offset + a FAT
   partition from sector 2048 with `zImage`, the DTB, `uRamdisk`).
3. Unique IP + MAC in the bake step, re-bake, write that `uRamdisk`.
4. Drop the panel's `hmi-site.cfg` on the FAT.
5. Flip **SW2 to "1M"**, insert the card, power on (~40 s). Non-destructive — flip
   SW2 back for the stock C-more.

---

## F. Panel gotchas

- **`reboot` is a no-op** → `devmem 0x020bc000 16 0x0004`.
- **No `scp`/SFTP** → `cat file | ssh root@PANEL 'cat > file'`.
- **RAM rootfs** → runtime changes die on reboot; permanence is the SD FAT.
- **md5-verify the card before rebooting.**
- **Never reuse an IP/MAC between panels.**

---

## G. Why this matters

Before this, the HMI binary hardcoded one panel's PLC address and title, so every
panel needed its own build and the whole thing lived on one machine. Now: one
binary, per-panel identity in a text file, build anywhere with Docker, deploy over
the network. Adding a panel is a card clone + a config file + a re-bake for the
unique IP — not a code fork.
