#!/bin/bash -e

# Compile and install CardputerZero kernel modules + overlay
install -d -m 0755 "${ROOTFS_DIR}/opt"
# The upstream config_setup target otherwise downloads this unpinned Gist.
install -m 0755 files/rpi-config.py "${ROOTFS_DIR}/opt/rpi-config.py"

on_chroot << 'CHROOT'
set -e

# Install build dependencies
# stage0 downloaded but did not install the headers. Install the VERSIONED
# headers package (linux-headers-<KVER>), NOT the meta-package linux-headers-rpi-v8
# which apt resolves to the repo's newer conflicting version.
KVER=$(ls /lib/modules/ | grep rpi-v8 | head -1)
if [ ! -d "/lib/modules/${KVER}/build" ] && [ ! -L "/lib/modules/${KVER}/build" ]; then
    echo "Installing headers for kernel ${KVER}..."
    apt-get install -y --no-install-recommends "linux-headers-${KVER}" || {
        echo "ERROR: apt could not install linux-headers-${KVER}"
        echo "Searching for cached .deb files..."
        find / -maxdepth 4 -name "linux-headers-${KVER}*.deb" 2>/dev/null
        exit 1
    }
fi

apt-get install -y --no-install-recommends \
    build-essential \
    device-tree-compiler \
    git

# Re-hold kernel packages to prevent accidental upgrades
apt-mark hold linux-base-rpi-v8 linux-image-rpi-v8 || true

# Pinned, not "latest main". Everything the panel, keypad, audio, IMU and battery
# need is compiled from this tree and its overlays land in /boot/firmware, so a
# silent upstream push changes what every later build ships, with nothing in the
# build output to show it. a3fd3e83 is main as of the 2026-11-30 image, which
# boots on real hardware; moving the pin should be its own deliberate commit.
# A shallow fetch-by-SHA downloads about what `clone --depth=1` did. If the commit
# ever becomes unreachable upstream (a force-push), this fails the build rather
# than quietly compiling something else - which is the point.
DTOVERLAYS_COMMIT=a3fd3e83c0247e16e194e7e40f7fc1f5be933dd4
rm -rf /tmp/dtoverlays
git init -q /tmp/dtoverlays
git -C /tmp/dtoverlays remote add origin \
    https://github.com/m5stack/m5stack-linux-dtoverlays.git
git -C /tmp/dtoverlays fetch --depth=1 origin "$DTOVERLAYS_COMMIT"
# A named branch rather than a bare FETCH_HEAD, matching what `git clone` left
# behind. Nothing in the Makefiles reads git state today, but a detached HEAD is
# one upstream change away from breaking a `git describe` or `symbolic-ref`.
git -C /tmp/dtoverlays checkout -q -b dtoverlays-pinned FETCH_HEAD
# Recorded so a fielded card says which driver source it was built from, and
# checked so the pin cannot be silently ineffectual.
git -C /tmp/dtoverlays rev-parse HEAD \
    > /etc/cardputerzero-dtoverlays.commit
if [ "$(cat /etc/cardputerzero-dtoverlays.commit)" != "$DTOVERLAYS_COMMIT" ]; then
    echo "ERROR: dtoverlays is at $(cat /etc/cardputerzero-dtoverlays.commit), not the pinned $DTOVERLAYS_COMMIT"
    exit 1
fi

KVER=$(ls /lib/modules/ | grep rpi-v8 | head -1)
export KERNELDIR="/lib/modules/${KVER}/build"
export EXTRADIR="/lib/modules/${KVER}/extra"

# make and install st7789v overlay + module
cd /tmp/dtoverlays/modules/CardputerZero
make KERNELDIR="$KERNELDIR" EXTRADIR="$EXTRADIR" CONFIG_CARDPUTERO_V0_5=y install
make KERNELDIR="$KERNELDIR" EXTRADIR="$EXTRADIR" CONFIG_CARDPUTERO_V0_5=y config_setup

# Reserve 64 MiB of contiguous memory for the KMS display driver.
DEFAULT_CONFIG="/boot/firmware/config.txt"
sed -i 's/^dtoverlay=vc4-kms-v3d$/dtoverlay=vc4-kms-v3d,cma-64/' "$DEFAULT_CONFIG"

# Update module dependencies
depmod -a "${KVER}"

# Clean up build artifacts only (keep all build tools for user driver builds)
rm -rf /tmp/dtoverlays

CHROOT
install -D -m 0755 files/cz-font "${ROOTFS_DIR}/usr/local/bin/cz-font"

# 02-run.sh drops the ` resize` cmdline token because the initramfs resize path
# (resize_early + set_partuuid) hangs on this board before switch_root, so grow
# the root partition and filesystem from userspace on first boot instead.
install -D -m 0755 files/resize-root "${ROOTFS_DIR}/usr/lib/cardputerzero/resize-root"
install -D -m 0644 files/cardputerzero-resize.service "${ROOTFS_DIR}/etc/systemd/system/cardputerzero-resize.service"
# The panel can come up completely dark on the first power-on after a long
# power-off, with every software indicator reading healthy and nothing in the
# journal to distinguish it from a good boot. panel-reinit re-sends the panel's
# init sequence with an FBIOBLANK cycle, but only when the measured off period
# makes that plausible - see its header for the measurement that decided this.
install -D -m 0755 files/panel-reinit "${ROOTFS_DIR}/usr/lib/cardputerzero/panel-reinit"
install -D -m 0644 files/cz-panel-reinit.service "${ROOTFS_DIR}/etc/systemd/system/cz-panel-reinit.service"
# raspberrypi-sys-mods' rpi-resize runs once on first boot and disables itself,
# and plain `systemctl disable` ends in a manager reload that suspends the whole
# job queue - 4676 ms here, the largest first-boot cost left after stage2/02
# guarded netplan's. The drop-in re-issues it with --no-reload; see the file for
# why the bare ExecStartPost= reset is required. The unit ships in
# stage2/01-sys-tweaks' raspberrypi-sys-mods, so it exists by this point.
install -D -m 0644 files/10-cz-no-reload.conf \
  "${ROOTFS_DIR}/etc/systemd/system/rpi-resize.service.d/10-cz-no-reload.conf"
on_chroot << 'CHROOT'
systemctl enable cardputerzero-resize.service
systemctl enable cz-panel-reinit.service
CHROOT
