#!/bin/bash -e

IMG_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.img"

unmount_image "${IMG_FILE}"

rm -f "${IMG_FILE}"

# Only the current name is removed above, so every build with a different date or
# commit left its ~3 GB working copy here forever: five had accumulated by
# 2026-11-27, about 12 GiB. These are working copies - the images worth keeping
# are the ones 05-finalise copies into deploy/ - so drop the stale ones.
#
# Match on IMG_NAME_GLOB rather than a bare *.img glob so unrelated files
# survive, and skip any image still backed by a loop device. The glob form has
# * where IMG_NAME's %v placeholder was, so working copies from other versions
# are candidates too - matching the resolved IMG_NAME would orphan them on every
# version bump. Falls back to IMG_NAME when the glob is unset.
#
# The expansion is deliberately UNQUOTED: quoting it would make the * inside
# IMG_NAME_GLOB a literal character and the pattern would match nothing. Neither
# value can contain whitespace (IMG_NAME comes from config, which this repo ships
# as cardputerzero-%v-console), so there is no word to split on.
# shellcheck disable=SC2086
for old in "${STAGE_WORK_DIR}"/*${IMG_NAME_GLOB:-$IMG_NAME}*.img; do
    [ -e "$old" ] || continue
    [ "$old" = "$IMG_FILE" ] && continue
    if losetup -a 2>/dev/null | grep -qF -- "($old)"; then
        echo "Keeping stale image still attached to a loop device: $(basename "$old")"
        continue
    fi
    echo "Removing stale working image: $(basename "$old")"
    rm -f -- "$old" "${old%.img}.info" "${old%.img}.bmap" "${old%.img}.sbom"
done

rm -rf "${ROOTFS_DIR}"
mkdir -p "${ROOTFS_DIR}"

BOOT_SIZE="$((512 * 1024 * 1024))"
ROOT_SIZE=$(du -x --apparent-size -s "${EXPORT_ROOTFS_DIR}" --exclude var/cache/apt/archives --exclude boot/firmware --block-size=1 | cut -f 1)

# All partition sizes and starts will be aligned to this size
ALIGN="$((8 * 1024 * 1024))"
# Add this much space to the calculated file size. This allows for
# some overhead (since actual space usage is usually rounded up to the
# filesystem block size) and gives some free space on the resulting
# image.
#
# 200 MiB was not enough, because 02-set-sources runs a full dist-upgrade
# INSIDE this already-fixed-size image. Measured from the 2026-12-24 failure:
# 69 upgraded + 2 new packages, 209 MB of .debs held in /var/cache/apt/archives
# for the whole unpack (apt-get clean only runs afterwards), plus dpkg's
# .dpkg-new duplicate of every file it replaces - mesa-vulkan-drivers alone is
# 128 MiB installed. The old margin left ~619 MiB and the run ENOSPC'd writing
# libvulkan_radeon.so.dpkg-new. ROOT_SIZE is also measured with --apparent-size,
# so block rounding eats further into the margin. 800 MiB covers the archives,
# the largest duplicate and that slack. The raw .img grows by the difference;
# bmap flashing only writes used blocks and first-boot resize absorbs the rest.
ROOT_MARGIN="$(echo "($ROOT_SIZE * 0.2 + 800 * 1024 * 1024) / 1" | bc)"

BOOT_PART_START=$((ALIGN))
BOOT_PART_SIZE=$(((BOOT_SIZE + ALIGN - 1) / ALIGN * ALIGN))
ROOT_PART_START=$((BOOT_PART_START + BOOT_PART_SIZE))
ROOT_PART_SIZE=$(((ROOT_SIZE + ROOT_MARGIN + ALIGN  - 1) / ALIGN * ALIGN))
IMG_SIZE=$((BOOT_PART_START + BOOT_PART_SIZE + ROOT_PART_SIZE))

truncate -s "${IMG_SIZE}" "${IMG_FILE}"

parted --script "${IMG_FILE}" mklabel msdos
parted --script "${IMG_FILE}" unit B mkpart primary fat32 "${BOOT_PART_START}" "$((BOOT_PART_START + BOOT_PART_SIZE - 1))"
parted --script "${IMG_FILE}" unit B mkpart primary ext4 "${ROOT_PART_START}" "$((ROOT_PART_START + ROOT_PART_SIZE - 1))"

echo "Creating loop device..."
cnt=0
until ensure_next_loopdev && LOOP_DEV="$(losetup --show --find --partscan "$IMG_FILE")"; do
	if [ $cnt -lt 5 ]; then
		cnt=$((cnt + 1))
		echo "Error in losetup.  Retrying..."
		sleep 5
	else
		echo "ERROR: losetup failed; exiting"
		exit 1
	fi
done

ensure_loopdev_partitions "$LOOP_DEV"

# Poll for partition device nodes to actually exist (race between losetup --partscan and udev)
BOOT_DEV="${LOOP_DEV}p1"
ROOT_DEV="${LOOP_DEV}p2"
for attempt in $(seq 1 20); do
	if [ -b "$BOOT_DEV" ] && [ -b "$ROOT_DEV" ]; then
		break
	fi
	echo "Waiting for partition devices... (attempt $attempt)"
	sleep 0.5
done

if [ ! -b "$BOOT_DEV" ] || [ ! -b "$ROOT_DEV" ]; then
	echo "ERROR: partition devices did not appear after 10 seconds"
	ls -l /dev/${LOOP_DEV}*
	exit 1
fi

ROOT_FEATURES="^huge_file"
for FEATURE in 64bit; do
if grep -q "$FEATURE" /etc/mke2fs.conf; then
	ROOT_FEATURES="^$FEATURE,$ROOT_FEATURES"
fi
done

if [ "$BOOT_SIZE" -lt 134742016 ]; then
	FAT_SIZE=16
else
	FAT_SIZE=32
fi

mkdosfs -n bootfs -F "$FAT_SIZE" -s 1 -v "$BOOT_DEV" > /dev/null
mkfs.ext4 -L rootfs -O "$ROOT_FEATURES" "$ROOT_DEV" > /dev/null

mount -v "$ROOT_DEV" "${ROOTFS_DIR}" -t ext4
mkdir -p "${ROOTFS_DIR}/boot/firmware"
mount -v "$BOOT_DEV" "${ROOTFS_DIR}/boot/firmware" -t vfat

rsync -aHAXx --exclude /var/cache/apt/archives --exclude /boot/firmware "${EXPORT_ROOTFS_DIR}/" "${ROOTFS_DIR}/"
rsync -rtx "${EXPORT_ROOTFS_DIR}/boot/firmware/" "${ROOTFS_DIR}/boot/firmware/"
