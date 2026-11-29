#!/bin/bash
# Flash a CardputerZero deploy image to an SD/TF card, behind guards.
#
# Usage: ./tools/flash-card.sh --device /dev/sdX [--image path.img] [--yes]
#        ./tools/flash-card.sh --survey
#
# Defaults to a DRY RUN: it identifies and validates the target, prints the
# plan, and changes nothing. Only --yes writes. Writing requires root.
#
# The guards exist because this host keeps backup drives attached alongside the
# card reader, and all of them present as USB disks. A "write to the removable
# USB device" heuristic is not safe here: on 2026-11-29, before the card was
# inserted, the only USB disk attached was /dev/sda - the LARGE-VOLUME BACKUP-VOL-A
# volume. So the target is never auto-picked, it must be named, and it is
# re-identified from sysfs/lsblk at run time and again immediately before the
# write rather than trusted from an earlier reading.
#
# Invariant: a probe that cannot be read is a REFUSAL, never a pass. An empty
# label list must not be mistaken for "no denylisted label".

set -euo pipefail

MAX_CARD_BYTES="${CZ_FLASH_MAX_BYTES:-68719476736}"   # 64 GiB
# Overridable so a newly attached backup drive can be denylisted without editing
# the script, and so each gate can be isolated in testing.
DENY_LABELS="${CZ_FLASH_DENY_LABELS-BACKUP-VOL-A BACKUP-VOL-B}"
DENY_SERIALS="${CZ_FLASH_DENY_SERIALS-SERIAL00000001 SERIAL00000002}"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Fake sysfs root so tests/cz-flash-card-guards.sh can exercise the gates
# against synthetic devices, the way cz-display-switch uses CZ_DS_ROOT.
SYS_ROOT="${CZ_FC_SYSROOT:-/sys}"
DEV_ROOT="${CZ_FC_DEVROOT:-/dev}"

DEVICE="" IMAGE="" ASSUME_YES=0 ALLOW_MISMATCH=0 SURVEY=0

die()  { echo "REFUSED: $*" >&2; exit 1; }
note() { echo "  $*"; }
human() { numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "${1}B"; }

usage() { sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --device)          DEVICE="${2:?--device needs a value}"; shift 2 ;;
        --device=*)        DEVICE="${1#*=}"; shift ;;
        --image)           IMAGE="${2:?--image needs a value}"; shift 2 ;;
        --image=*)         IMAGE="${1#*=}"; shift ;;
        --yes)             ASSUME_YES=1; shift ;;
        --allow-mismatch)  ALLOW_MISMATCH=1; shift ;;
        --survey)          SURVEY=1; shift ;;
        -h|--help)         usage 0 ;;
        *)                 echo "unknown argument: $1" >&2; usage 1 ;;
    esac
done

# ---------------------------------------------------------------- probes ----
# Each returns non-zero if it could not read the value. Callers MUST check the
# status; none of them may die, because die inside $(...) only exits the
# subshell and the parent would carry on with an empty string.

sysfs() {  # sysfs <disk> <attr>
    local p="$SYS_ROOT/block/$1/$2" v
    [ -r "$p" ] || return 1
    v="$(tr -d '\0' < "$p")" || return 1
    [ -n "$v" ] || return 1
    echo "$v"
}

disk_bytes() {  # disk_bytes <disk>
    local s; s="$(sysfs "$1" size)" || return 1
    echo $(( s * 512 ))
}

lsblk_col() {  # lsblk_col <disk> <COLUMN>
    local out
    out="$(lsblk -dno "$2" "$DEV_ROOT/$1" 2>/dev/null)" || return 1
    out="$(echo "$out" | sed -e 's/\\x20/ /g' -e 's/[[:space:]]*$//')"
    [ -n "$out" ] || return 1
    echo "$out"
}

disk_labels() {  # disk_labels <disk>: one label per line, disk + partitions
    local out
    # lsblk rejects -l with -r ("mutually exclusive arguments"); that empty
    # result is indistinguishable from "no labels", so use -P and check status.
    out="$(lsblk -Pno LABEL "$DEV_ROOT/$1" 2>/dev/null)" || return 1
    echo "$out" | sed -n 's/^LABEL="\(.*\)"$/\1/p' | grep -v '^$' || true
}

disk_mounts() {  # disk_mounts <disk>: one mount TARGET per line
    local d="$DEV_ROOT/$1" all line tgt src
    all="$(findmnt -Pn -o TARGET,SOURCE 2>/dev/null)" || return 1
    [ -n "$all" ] || return 1
    while read -r line; do
        [ -n "$line" ] || continue
        tgt="${line#TARGET=\"}"; tgt="${tgt%%\"*}"
        src="${line#*SOURCE=\"}"; src="${src%%\"*}"
        case "$src" in
            "$d"|"$d"[0-9p]*) echo "$tgt" ;;
        esac
    done <<< "$all"
}

root_disk() {  # the disk the running / lives on - never a valid target
    local src base
    src="$(findmnt -no SOURCE / 2>/dev/null)" || return 1
    base="$(basename "$src")"
    case "$base" in
        nvme*n*p[0-9]*) echo "$base" | sed 's/p[0-9]*$//' ;;
        mmcblk*p[0-9]*) echo "$base" | sed 's/p[0-9]*$//' ;;
        *)              echo "${base%%[0-9]*}" ;;
    esac
}

# ------------------------------------------------------------------ gate ----

inspect() {  # inspect <disk>: prints identity + verdict; 0 only if flashable
    local d="$1" dev="$DEV_ROOT/$1" bytes tran model serial labels mounts sysm rd

    # Display derives from DEV_ROOT too, so the name printed is always the node
    # that would actually be written - never a hardcoded /dev path.
    if [ ! -e "$dev" ];   then note "ABSENT   $dev"; return 1; fi
    if [ ! -d "$SYS_ROOT/block/$d" ]; then note "SKIP     $dev is not a whole disk"; return 1; fi

    if ! bytes="$(disk_bytes "$d")"; then
        note "  $dev  UNREADABLE size -> refusing (a probe that fails is not a pass)"
        return 1
    fi
    tran="$(lsblk_col "$d" TRAN 2>/dev/null)"   || tran="?"
    model="$(lsblk_col "$d" MODEL 2>/dev/null)" || model="?"
    serial="$(lsblk_col "$d" SERIAL 2>/dev/null)" || serial=""

    if ! labels="$(disk_labels "$d" | paste -sd, -)"; then
        note "  $dev  UNREADABLE labels -> refusing"; return 1
    fi
    if ! mounts="$(disk_mounts "$d" | paste -sd, -)"; then
        note "  $dev  UNREADABLE mount list -> refusing"; return 1
    fi

    printf '  %-9s %-8s %-22s %-6s %s\n' \
        "$dev" "$(human "$bytes")" "$model" "$tran" "${labels:-no labels}"

    [ "$bytes" -eq 0 ] && { note "           -> empty reader slot (0 bytes)"; return 1; }
    [ "$bytes" -gt "$MAX_CARD_BYTES" ] \
        && { note "           -> too large for a card (> $(human "$MAX_CARD_BYTES"))"; return 1; }
    [ "$tran" = "nvme" ] && { note "           -> internal nvme disk"; return 1; }

    local l s
    for l in $DENY_LABELS; do
        case ",$labels," in
            *",$l,"*) note "           -> carries denylisted label '$l'"; return 1 ;;
        esac
    done
    if [ -n "$serial" ]; then
        for s in $DENY_SERIALS; do
            [ "$serial" = "$s" ] && { note "           -> denylisted serial $s"; return 1; }
        done
    fi

    local rem ro
    rem="$(sysfs "$d" removable)" || { note "           -> removable flag unreadable"; return 1; }
    [ "$rem" = "1" ] || { note "           -> sysfs removable=$rem (USB enclosures report 0)"; return 1; }
    ro="$(sysfs "$d" ro)" || { note "           -> ro flag unreadable"; return 1; }
    [ "$ro" = "0" ] || { note "           -> read-only / write-protect engaged"; return 1; }

    if rd="$(root_disk)" && [ "$d" = "$rd" ]; then
        note "           -> hosts the running root filesystem"; return 1
    fi

    sysm="$(disk_mounts "$d" | grep -xE '/|/boot|/boot/efi|/home|/usr|/var|\[SWAP\]')" || true
    if [ -n "$sysm" ]; then
        note "           -> holds a system mount: $(echo "$sysm" | paste -sd, -)"; return 1
    fi

    note "           -> CANDIDATE (mounted: ${mounts:-none})"
    return 0
}

survey() {
    echo "Block devices on this host:"
    local d found=0
    for d in $(lsblk -dnro NAME 2>/dev/null); do
        if inspect "$d"; then found=1; fi
    done
    [ "$found" -eq 1 ] || echo "  (no flashable card found - is it inserted?)"
    echo ""
    echo "Nothing was written. Re-run with --device /dev/sdX to plan a specific target."
}

# ------------------------------------------------------------------ plan ----

[ "$SURVEY" -eq 1 ] && { survey; exit 0; }
[ -n "$DEVICE" ] || { echo "no --device given" >&2; echo "" >&2; survey >&2; exit 1; }

DISK="$(basename "$DEVICE")"
DEVICE="$DEV_ROOT/$DISK"

echo "=========================================================="
echo " CardputerZero card flash"
echo "=========================================================="

[ -e "$DEVICE" ]        || die "$DEVICE does not exist"
[ -d "$SYS_ROOT/block/$DISK" ] || die "$DEVICE is not a whole disk"

if [ -n "$IMAGE" ]; then
    [ -r "$IMAGE" ] || die "image not readable: $IMAGE"
else
    IMAGE="$(ls -1t "$REPO_ROOT"/deploy/*.img 2>/dev/null | head -1 || true)"
    [ -n "$IMAGE" ] || die "no --image given and no deploy/*.img found"
fi

IMG_BYTES="$(stat -c%s "$IMAGE")"
# deploy/ names embed the build commit: <date>-<name>-<7hex>-lite.img
IMG_COMMIT="$(basename "$IMAGE" | sed -n 's/.*-\([0-9a-f]\{7\}\)-lite\.img$/\1/p')"
HEAD_COMMIT="$(git -C "$REPO_ROOT" rev-parse --short=7 HEAD 2>/dev/null || true)"

echo " Image:  $IMAGE"
echo "         $(human "$IMG_BYTES")   build ${IMG_COMMIT:-unknown}   HEAD ${HEAD_COMMIT:-unknown}"

# The point of a rebuild is that HEAD lands on the card; do not flash a stale
# image by accident just because it is the newest file in deploy/.
if [ -n "$HEAD_COMMIT" ] && [ "$IMG_COMMIT" != "$HEAD_COMMIT" ]; then
    echo ""
    echo " WARNING: newest image is built from ${IMG_COMMIT:-an unknown commit}, HEAD is $HEAD_COMMIT."
    [ "$ALLOW_MISMATCH" -eq 1 ] \
        || die "stale image; rebuild first, or pass --allow-mismatch to flash it anyway"
    note "--allow-mismatch given, proceeding with ${IMG_COMMIT:-unknown}"
fi

echo ""
echo " Target: $DEVICE"
inspect "$DISK" || die "$DEVICE failed the safety gate (reasons above)"

DEV_BYTES="$(disk_bytes "$DISK")" || die "cannot re-read size of $DEVICE"
DEV_MODEL="$(lsblk_col "$DISK" MODEL)" || DEV_MODEL="?"
[ "$DEV_BYTES" -ge "$IMG_BYTES" ] \
    || die "image ($(human "$IMG_BYTES")) does not fit on $(human "$DEV_BYTES")"
note "fits: $(human "$IMG_BYTES") image into $(human "$DEV_BYTES") card"

echo ""
echo " Plan:"
note "1. unmount every partition of $DEVICE"
note "2. dd the image to $DEVICE (bs=4M, conv=fsync)"
note "3. flush, then compare the MBR disk identifier and partition table"
echo ""
echo "*** This ERASES $DEVICE: $DEV_MODEL $(human "$DEV_BYTES") ***"
echo ""

if [ "$ASSUME_YES" -ne 1 ]; then
    echo "DRY RUN - nothing was written. To apply:"
    echo "  sudo bash $REPO_ROOT/tools/flash-card.sh --device $DEVICE --image $IMAGE --yes"
    exit 0
fi

[ "$(id -u)" -eq 0 ] || die "--yes needs root; run with sudo"

# --- re-verify the target immediately before writing, not from the reads above
if ! inspect "$DISK" > /tmp/.cz-flash-recheck.$$ 2>&1; then
    cat /tmp/.cz-flash-recheck.$$; rm -f /tmp/.cz-flash-recheck.$$
    die "$DEVICE failed the safety gate on re-check at write time"
fi
rm -f /tmp/.cz-flash-recheck.$$
[ "$(disk_bytes "$DISK")" = "$DEV_BYTES" ] || die "$DEVICE changed size at write time - re-run"
echo "Re-checked $DEVICE at write time: still a valid card target."

# --- unmount, then abort if anything remains ---
echo ""
echo "Unmounting $DEVICE..."
if MOUNTS="$(disk_mounts "$DISK")" && [ -n "$MOUNTS" ]; then
    while read -r m; do
        [ -n "$m" ] || continue
        echo "  umount $m"
        umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || die "could not unmount $m"
    done <<< "$MOUNTS"
else
    echo "  (nothing mounted)"
fi
sync
if REMAINING="$(disk_mounts "$DISK")" && [ -n "$REMAINING" ]; then
    die "still mounted after unmount attempts: $(echo "$REMAINING" | paste -sd, -)"
fi
echo "  no mounts remain"

# --- write ---
echo ""
echo "Writing $(basename "$IMAGE") -> $DEVICE"
dd if="$IMAGE" of="$DEVICE" bs=4M conv=fsync status=progress
sync
blockdev --flushbufs "$DEVICE" 2>/dev/null || true
partprobe "$DEVICE" 2>/dev/null || true

# --- verify: MBR disk identifier (0x1B8, 4 bytes) + partition table (0x1BE, 64)
echo ""
echo "Verifying..."
read_id() { dd if="$1" bs=1 skip=440 count=4  status=none | od -An -tx1 | tr -d ' \n'; }
read_pt() { dd if="$1" bs=1 skip=446 count=64 status=none | od -An -tx1 | tr -d ' \n'; }

IMG_ID="$(read_id "$IMAGE")" || die "could not read the image's MBR identifier"
DEV_ID="$(read_id "$DEVICE")" || die "could not read back the card's MBR identifier"
IMG_PT="$(read_pt "$IMAGE")" || die "could not read the image's partition table"
DEV_PT="$(read_pt "$DEVICE")" || die "could not read back the card's partition table"

FAIL=0
if [ -n "$IMG_ID" ] && [ "$IMG_ID" = "$DEV_ID" ]; then
    echo "  ✓ MBR disk identifier matches: $DEV_ID"
else
    echo "  ✗ MBR disk identifier mismatch: image=$IMG_ID card=$DEV_ID"; FAIL=1
fi
if [ -n "$IMG_PT" ] && [ "$IMG_PT" = "$DEV_PT" ]; then
    echo "  ✓ partition table (64 bytes) matches"
else
    echo "  ✗ partition table mismatch"; FAIL=1
fi

echo ""
[ "$FAIL" -eq 0 ] || die "verification failed - the card is not a faithful copy, do not boot it"

echo "Done. $DEVICE now holds $(basename "$IMAGE")."
echo ""
echo "Note: the rootfs partition will still show the image's own size until the"
echo "card's first boot expands it. That is expected, not a failed write."
echo ""
lsblk -o NAME,SIZE,LABEL,FSTYPE,MOUNTPOINT "$DEVICE"
