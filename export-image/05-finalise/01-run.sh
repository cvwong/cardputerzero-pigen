#!/bin/bash -e

IMG_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.img"
INFO_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.info"
SBOM_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.sbom"
BMAP_FILE="${STAGE_WORK_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.bmap"

on_chroot <<- EOF
	update-initramfs -k all -c
	if hash hardlink 2>/dev/null; then
		hardlink -t /usr/share/doc
	fi
	if [ -f /usr/lib/systemd/system/apt-listchanges.service ]; then
		python3 -m apt_listchanges.populate_database --profile apt
		systemctl disable apt-listchanges.timer
	fi
	install -m 755 -o systemd-timesync -g systemd-timesync -d /var/lib/systemd/timesync
	install -m 644 -o systemd-timesync -g systemd-timesync /dev/null /var/lib/systemd/timesync/clock
EOF

if [ -f "${ROOTFS_DIR}/etc/initramfs-tools/update-initramfs.conf" ]; then
	sed -i 's/^update_initramfs=.*/update_initramfs=yes/' "${ROOTFS_DIR}/etc/initramfs-tools/update-initramfs.conf"
	sed -i 's/^MODULES=.*/MODULES=dep/' "${ROOTFS_DIR}/etc/initramfs-tools/initramfs.conf"
fi

if [ -d "${ROOTFS_DIR}/home/${FIRST_USER_NAME}/.config" ]; then
	chmod 700 "${ROOTFS_DIR}/home/${FIRST_USER_NAME}/.config"
fi

rm -f "${ROOTFS_DIR}/usr/bin/qemu-arm-static"

if [ "${USE_QEMU}" != "1" ]; then
	if [ -e "${ROOTFS_DIR}/etc/ld.so.preload.disabled" ]; then
		mv "${ROOTFS_DIR}/etc/ld.so.preload.disabled" "${ROOTFS_DIR}/etc/ld.so.preload"
	fi
fi

rm -f "${ROOTFS_DIR}/etc/network/interfaces.dpkg-old"

rm -f "${ROOTFS_DIR}/etc/apt/sources.list~"
rm -f "${ROOTFS_DIR}/etc/apt/trusted.gpg~"

rm -f "${ROOTFS_DIR}/etc/passwd-"
rm -f "${ROOTFS_DIR}/etc/group-"
rm -f "${ROOTFS_DIR}/etc/shadow-"
rm -f "${ROOTFS_DIR}/etc/gshadow-"
rm -f "${ROOTFS_DIR}/etc/subuid-"
rm -f "${ROOTFS_DIR}/etc/subgid-"

rm -f "${ROOTFS_DIR}"/var/cache/debconf/*-old
rm -f "${ROOTFS_DIR}"/var/lib/dpkg/*-old

rm -f "${ROOTFS_DIR}"/usr/share/icons/*/icon-theme.cache

rm -f "${ROOTFS_DIR}/var/lib/dbus/machine-id"

# Match official RPi pi-gen: write "uninitialized" so systemd 257 detects first boot.
# systemd treats both empty and "uninitialized" as first-boot trigger.
# Official RPi OS uses this exact approach and firstboot works.
echo "uninitialized" > "${ROOTFS_DIR}/etc/machine-id"

ln -nsf /proc/mounts "${ROOTFS_DIR}/etc/mtab"

find "${ROOTFS_DIR}/var/log/" -type f -exec cp /dev/null {} \;

rm -f "${ROOTFS_DIR}/root/.vnc/private.key"
rm -f "${ROOTFS_DIR}/etc/vnc/updateid"

update_issue "$(basename "${EXPORT_DIR}")"
install -m 644 "${ROOTFS_DIR}/etc/rpi-issue" "${ROOTFS_DIR}/boot/firmware/issue.txt"
if ! [ -L "${ROOTFS_DIR}/boot/issue.txt" ]; then
	ln -s firmware/issue.txt "${ROOTFS_DIR}/boot/issue.txt"
fi

cp "$ROOTFS_DIR/etc/rpi-issue" "$INFO_FILE"
# The release version, so the artifact set is self-describing and the device's
# /etc/cz/version can be checked against it without correlating the git stamp.
: "${CZ_VERSION:?CZ_VERSION is not set - build.sh must export it from VERSION}"
printf 'CardputerZero version: %s\n' "$CZ_VERSION" >> "$INFO_FILE"

{
	if [ -f "$ROOTFS_DIR/usr/share/doc/raspberrypi-kernel/changelog.Debian.gz" ]; then
		firmware=$(zgrep "firmware as of" \
			"$ROOTFS_DIR/usr/share/doc/raspberrypi-kernel/changelog.Debian.gz" | \
			head -n1 | sed  -n 's|.* \([^ ]*\)$|\1|p')
		printf "\nFirmware: https://github.com/raspberrypi/firmware/tree/%s\n" "$firmware"

		kernel="$(curl -s -L "https://github.com/raspberrypi/firmware/raw/$firmware/extra/git_hash")"
		printf "Kernel: https://github.com/raspberrypi/linux/tree/%s\n" "$kernel"

		uname="$(curl -s -L "https://github.com/raspberrypi/firmware/raw/$firmware/extra/uname_string7")"
		printf "Uname string: %s\n" "$uname"
	fi

	printf "\nPackages:\n"
	dpkg -l --root "$ROOTFS_DIR"
} >> "$INFO_FILE"

if hash syft 2>/dev/null; then
	syft scan dir:"${ROOTFS_DIR}" \
		--base-path="${ROOTFS_DIR}" \
		--source-name="${IMG_NAME}${IMG_SUFFIX}" \
		--source-version="${IMG_DATE}" \
		-o spdx-json="${SBOM_FILE}"
fi

ROOT_DEV="$(awk "\$2 == \"${ROOTFS_DIR}\" {print \$1}" /etc/mtab)"

unmount "${ROOTFS_DIR}"
zerofree "${ROOT_DEV}"

unmount_image "${IMG_FILE}"

if hash bmaptool 2>/dev/null; then
	bmaptool create \
		-o "${BMAP_FILE}" \
		"${IMG_FILE}"
fi

mkdir -p "${DEPLOY_DIR}"

rm -f "${DEPLOY_DIR}/${ARCHIVE_FILENAME}${IMG_SUFFIX}.*"
rm -f "${DEPLOY_DIR}/${IMG_FILENAME}${IMG_SUFFIX}.img"

case "${DEPLOY_COMPRESSION}" in
zip)
	pushd "${STAGE_WORK_DIR}" > /dev/null
	zip -"${COMPRESSION_LEVEL}" \
	"${DEPLOY_DIR}/${ARCHIVE_FILENAME}${IMG_SUFFIX}.zip" "$(basename "${IMG_FILE}")"
	popd > /dev/null
	;;
gz)
	pigz --force -"${COMPRESSION_LEVEL}" "$IMG_FILE" --stdout > \
	"${DEPLOY_DIR}/${ARCHIVE_FILENAME}${IMG_SUFFIX}.img.gz"
	;;
xz)
	xz --compress --force --threads 0 --memlimit-compress=50% -"${COMPRESSION_LEVEL}" \
	--stdout "$IMG_FILE" > "${DEPLOY_DIR}/${ARCHIVE_FILENAME}${IMG_SUFFIX}.img.xz"
	;;
none | *)
	cp "$IMG_FILE" "$DEPLOY_DIR/"
;;
esac

if [ -f "${SBOM_FILE}" ]; then
	xz -c "${SBOM_FILE}" > "$DEPLOY_DIR/$(basename "${SBOM_FILE}").xz"
fi
if [ -f "${BMAP_FILE}" ]; then
	cp "$BMAP_FILE" "$DEPLOY_DIR/"
fi
cp "$INFO_FILE" "$DEPLOY_DIR/"

# --- deploy/ retention ---
# Nothing ever removed a deployed image, so every build added another ~3.3 GB
# set and four had accumulated by 2026-11-28. Keep the newest DEPLOY_KEEP sets,
# counting the one just written above as a keeper, so the directory settles at
# DEPLOY_KEEP sets rather than DEPLOY_KEEP plus one. Set DEPLOY_KEEP=0 to turn
# retention off.
#
# Ranked by mtime rather than by parsing IMG_DATE or the commit-hash suffix, so
# a filename change cannot upset the order. Scoped to IMG_NAME_GLOB exactly as
# the working-copy prune in prerun.sh is, so unrelated files are never candidates
# but artifacts of every version are: matching the resolved IMG_NAME would make
# retention version-specific and orphan the previous release's set on each bump.
# Artifacts are grouped into sets by stem so one build's .img/.bmap/.info/.sbom
# go together; a leading "image_" is normalised away because that is the prefix
# ARCHIVE_FILENAME adds when DEPLOY_COMPRESSION is not "none".
DEPLOY_KEEP="${DEPLOY_KEEP:-3}"
if [ "$DEPLOY_KEEP" -gt 0 ] 2>/dev/null; then
	declare -A DEPLOY_SET_MTIME=()
	# Stems listed in ${DEPLOY_DIR}/.keep are never pruned and do NOT count
	# against DEPLOY_KEEP, so the directory holds the DEPLOY_KEEP newest sets plus
	# whatever is pinned. One stem per line; # starts a comment; a leading image_
	# and a trailing .img/.bmap/.info/.sbom/.zip are stripped, so pasting a
	# filename works. Use it for an image currently written to a card: retention
	# ranks by mtime alone and would otherwise recycle it once newer builds land.
	declare -A DEPLOY_PINNED=()
	declare -A DEPLOY_PINNED_SEEN=()
	if [ -r "${DEPLOY_DIR}/.keep" ]; then
		while IFS= read -r keep_line || [ -n "$keep_line" ]; do
			keep_line="${keep_line%%#*}"
			keep_line="$(basename "$(printf '%s' "$keep_line" | tr -d '[:space:]')")"
			[ -n "$keep_line" ] && [ "$keep_line" != "." ] || continue
			case "$keep_line" in
			*.img.gz | *.img.xz) keep_line="${keep_line%.img.*}" ;;
			*.sbom.xz) keep_line="${keep_line%.sbom.xz}" ;;
			*.img | *.bmap | *.info | *.sbom | *.zip) keep_line="${keep_line%.*}" ;;
			esac
			DEPLOY_PINNED["${keep_line#image_}"]=1
		done < "${DEPLOY_DIR}/.keep"
	fi
	# UNQUOTED on purpose: quoting would turn the * inside IMG_NAME_GLOB into a
	# literal character and retention would silently match nothing.
	# shellcheck disable=SC2086
	for artifact in "${DEPLOY_DIR}"/*${IMG_NAME_GLOB:-$IMG_NAME}*; do
		[ -e "$artifact" ] || continue
		base="$(basename "$artifact")"
		case "$base" in
		*.img.gz | *.img.xz) stem="${base%.img.*}" ;;
		*.sbom.xz) stem="${base%.sbom.xz}" ;;
		*.img | *.bmap | *.info | *.sbom | *.zip) stem="${base%.*}" ;;
		*) continue ;;
		esac
		stem="${stem#image_}"
		if [ -n "${DEPLOY_PINNED[$stem]:-}" ]; then
			DEPLOY_PINNED_SEEN[$stem]=1
			continue
		fi
		mtime="$(stat -c %Y "$artifact" 2>/dev/null)" || continue
		if [ -z "${DEPLOY_SET_MTIME[$stem]:-}" ] || [ "$mtime" -gt "${DEPLOY_SET_MTIME[$stem]}" ]; then
			DEPLOY_SET_MTIME[$stem]="$mtime"
		fi
	done

	if [ "${#DEPLOY_PINNED[@]}" -gt 0 ]; then
		echo "deploy/.keep protects ${#DEPLOY_PINNED[@]} set(s) from retention"
		for pin in "${!DEPLOY_PINNED[@]}"; do
			[ -n "${DEPLOY_PINNED_SEEN[$pin]:-}" ] || \
				echo "WARNING: .keep entry matches no artifact in ${DEPLOY_DIR}: ${pin}"
		done
	fi

	if [ "${#DEPLOY_SET_MTIME[@]}" -gt "$DEPLOY_KEEP" ]; then
		# Sort newest first, drop the DEPLOY_KEEP keepers, remove the rest.
		while IFS= read -r stale; do
			[ -n "$stale" ] || continue
			if losetup -a 2>/dev/null | grep -qF -- "${DEPLOY_DIR}/${stale}"; then
				echo "Keeping deployed image still attached to a loop device: ${stale}"
				continue
			fi
			echo "Removing old deployed image: ${stale}"
			rm -f -- "${DEPLOY_DIR}/${stale}.img" \
				"${DEPLOY_DIR}/${stale}.bmap" \
				"${DEPLOY_DIR}/${stale}.info" \
				"${DEPLOY_DIR}/${stale}.sbom" \
				"${DEPLOY_DIR}/${stale}.sbom.xz" \
				"${DEPLOY_DIR}/image_${stale}.img.gz" \
				"${DEPLOY_DIR}/image_${stale}.img.xz" \
				"${DEPLOY_DIR}/image_${stale}.zip"
		done < <(for stem in "${!DEPLOY_SET_MTIME[@]}"; do
			printf '%s\t%s\n' "${DEPLOY_SET_MTIME[$stem]}" "$stem"
		done | sort -rn | tail -n +"$((DEPLOY_KEEP + 1))" | cut -f2-)
	fi
fi
