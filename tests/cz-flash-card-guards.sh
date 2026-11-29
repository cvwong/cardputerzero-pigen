#!/bin/bash
# Unit test for tools/flash-card.sh: the guards that decide what may be written.
# Flashing is destructive and the danger here is concrete - this host keeps
# backup drives attached next to the card reader and all of them present as USB
# disks, so a wrong-target write is unrecoverable. The real card cannot be used
# to prove a refusal, so the script is run against a synthetic sysfs/dev tree
# (CZ_FC_SYSROOT / CZ_FC_DEVROOT) with stubbed lsblk, findmnt, dd, umount and
# id. Nothing here touches a real block device.
#
# Covers: every refusal gate firing on its own (not merely being short-circuited
# by an earlier one), an unreadable probe being a refusal rather than a pass
# (lsblk -l with -r exits 1 and yields empty output, which once silently
# disabled the label denylist and the mount gate), the stale-image guard, the
# dry run performing no write, and the post-write MBR comparison actually
# failing when the bytes differ.
#
# Run: bash tests/cz-flash-card-guards.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
FC="$HERE/../tools/flash-card.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

[ -f "$FC" ] || { bad "flash-card.sh not found at $FC"; exit 1; }

# ------------------------------------------------------------ fake devices ---
DEV="$WORK/dev"; SYS="$WORK/sys/block"; BIN="$WORK/bin"
mkdir -p "$DEV" "$SYS" "$BIN"

CARD_SECTORS=61069312        # 29.1 GiB, the real TF card's size
BIG_SECTORS=1000204800       # 477 GiB, the backup drives' size

# name size_sectors tran model serial removable ro labels mounts
add_dev() {
    local n="$1" sectors="$2" tran="$3" model="$4" serial="$5" rem="$6" ro="$7" labels="$8" mounts="$9"
    : > "$DEV/$n"
    mkdir -p "$SYS/$n"
    printf '%s' "$sectors" > "$SYS/$n/size"
    printf '%s' "$rem"     > "$SYS/$n/removable"
    printf '%s' "$ro"      > "$SYS/$n/ro"
    printf '%s\t%s\t%s\t%s\t%s\n' "$n" "$tran" "$model" "$serial" "$labels" >> "$WORK/table.tsv"
    local m
    for m in ${mounts//,/ }; do
        printf '%s\t%s\n' "$m" "$n" >> "$WORK/mounts.tsv"
    done
}
: > "$WORK/table.tsv"; : > "$WORK/mounts.tsv"

add_dev sda     "$BIG_SECTORS"   usb  "NVME-MODEL NVMe" SERIAL00000001    0 0 "BACKUP-VOL-A" ""
add_dev sdb     0                usb  "MassStorageClass"  0000000         1 0 ""            ""
add_dev sdc     "$CARD_SECTORS"  usb  "MassStorageClass"  0000000         1 0 "bootfs,rootfs" "/media/cvwong/bootfs"
add_dev sdd     "$CARD_SECTORS"  usb  "CardReader"        1111111         1 0 "BACKUP-VOL-A" ""
add_dev sde     "$CARD_SECTORS"  usb  "CardReader"        2222222         0 0 ""            ""
add_dev sdf     "$CARD_SECTORS"  usb  "CardReader"        3333333         1 1 ""            ""
add_dev sdg     "$CARD_SECTORS"  nvme "NVMeDisk"          4444444         1 0 ""            ""
add_dev sdh     "$CARD_SECTORS"  usb  "CardReader"        5555555         1 0 ""            "/"
add_dev sdi     "$CARD_SECTORS"  usb  "CardReader"        SERIAL00000001    1 0 ""            ""
add_dev sdz     2048             usb  "TinyCard"          9999999         1 0 ""            ""
add_dev nvme0n1 "$BIG_SECTORS"   nvme "SSD-VENDOR"          SERIAL00000002 0 0 ""           "/"
# A partition node with no sysfs/block entry: must be rejected as not a whole disk.
: > "$DEV/sdc1"
printf '%s\t%s\n' "/media/cvwong/bootfs" "sdc" > "$WORK/mounts.tsv"
printf '%s\t%s\n' "/" "sdh"    >> "$WORK/mounts.tsv"
printf '%s\t%s\n' "/" "nvme0n1" >> "$WORK/mounts.tsv"

# ------------------------------------------------------------------ stubs ---
cat > "$BIN/lsblk" <<'EOF'
#!/bin/bash
# Answers only the forms flash-card.sh uses. Any other form is a hard error so
# a new call site cannot be satisfied by an accidental empty result.
args="$*"
case "$args" in
    "-dnro NAME"*)
        awk -F'\t' '{print $1}' "$TABLE" ;;
    "-dno "*|" -dno "*)
        dev="${3##*/}"
        line="$(awk -F'\t' -v d="$dev" '$1==d' "$TABLE")"
        [ -n "$line" ] || exit 1
        [ -n "${LSBLK_FAIL_COL:-}" ] && [ "$2" = "$LSBLK_FAIL_COL" ] && exit 1
        case "$2" in
            TRAN)   echo "$line" | cut -f2 ;;
            MODEL)  echo "$line" | cut -f3 ;;
            SERIAL) echo "$line" | cut -f4 ;;
            *)      exit 1 ;;
        esac ;;
    "-o NAME,SIZE,LABEL,FSTYPE,MOUNTPOINT "*)
        echo "${3##*/}  (stub: post-write listing)" ;;
    "-Pno LABEL "*)
        dev="${3##*/}"
        line="$(awk -F'\t' -v d="$dev" '$1==d' "$TABLE")"
        [ -n "${LSBLK_FAIL_COL:-}" ] && [ "$LSBLK_FAIL_COL" = LABEL ] && exit 1
        echo "LABEL=\"\""
        printf '%s\n' "$line" | cut -f5 | tr ',' '\n' | while read -r l; do
            if [ -n "$l" ]; then echo "LABEL=\"$l\""; fi
        done
        # A label-less device is a successful query with no labels, not a
        # failure; an exit 1 here would read as "probe unreadable".
        exit 0 ;;
    *) echo "stub lsblk: unhandled args: $args" >&2; exit 1 ;;
esac
EOF

cat > "$BIN/findmnt" <<'EOF'
#!/bin/bash
case "$*" in
    "-Pn -o TARGET,SOURCE")
        while IFS=$'\t' read -r tgt src; do
            printf 'TARGET="%s" SOURCE="%s%s"\n' "$tgt" "$DEVROOT/" "$src"
        done < "$MOUNTS" ;;
    "-no SOURCE /") echo "$DEVROOT/nvme0n1p3" ;;
    *) echo "stub findmnt: unhandled args: $*" >&2; exit 1 ;;
esac
EOF

cat > "$BIN/dd" <<'EOF'
#!/bin/bash
# of= present means the destructive write: log it, write nothing.
# Otherwise it is a verification read: emit deterministic bytes.
if="" of="" count=""
for a in "$@"; do
    case "$a" in
        if=*)    if="${a#if=}" ;;
        of=*)    of="${a#of=}" ;;
        count=*) count="${a#count=}" ;;
    esac
done
if [ -n "$of" ]; then
    printf 'WRITE %s -> %s\n' "$if" "$of" >> "$DDLOG"
    exit 0
fi
printf 'READ %s count=%s\n' "$if" "$count" >> "$DDLOG"
if [ -n "${DD_CORRUPT:-}" ] && [ "$if" != "$IMGPATH" ]; then
    # Simulate a card whose bytes differ from the image's.
    [ "$count" = 4 ] && printf 'XXXX' || head -c 64 /dev/zero | tr '\0' 'X'
else
    [ "$count" = 4 ] && printf '\xde\xad\xbe\xef' || head -c 64 /dev/zero
fi
EOF

for s in umount blockdev partprobe sync; do
    printf '#!/bin/bash\nexit 0\n' > "$BIN/$s"
done
printf '#!/bin/bash\necho 0\n' > "$BIN/id"     # the write path requires root
chmod +x "$BIN"/*

export PATH="$BIN:$PATH"
export TABLE="$WORK/table.tsv" MOUNTS="$WORK/mounts.tsv" DEVROOT="$DEV"
export DDLOG="$WORK/dd.log"
export CZ_FC_SYSROOT="$WORK/sys" CZ_FC_DEVROOT="$DEV"

# ------------------------------------------------------------------ images ---
HEAD7="$(git -C "$HERE/.." rev-parse --short=7 HEAD 2>/dev/null || echo unknown)"
IMG_MATCH="$WORK/deploy/2026-11-29-cardputerzero-v5-console-${HEAD7}-lite.img"
IMG_STALE="$WORK/deploy/2026-11-28-cardputerzero-v5-console-deadbee-lite.img"
mkdir -p "$WORK/deploy"
# head, not dd: dd is stubbed on PATH from here on and would write nothing.
head -c 65536 /dev/zero > "$IMG_MATCH"
head -c 65536 /dev/zero > "$IMG_STALE"
export IMGPATH="$IMG_MATCH"

run() {  # run <extra-args...> ; echoes output, sets RC
    OUT="$(bash "$FC" "$@" 2>&1)"; RC=$?
}
refused() {  # refused <device> <expected-reason-substring> <env overrides...>
    local dev="$1" want="$2"; shift 2
    : > "$DDLOG"
    OUT="$(env "$@" bash "$FC" --device "$dev" --image "$IMG_MATCH" --allow-mismatch 2>&1)"; RC=$?
    if [ "$RC" -eq 0 ]; then
        bad "$dev was NOT refused (expected '$want')"
    elif ! grep -qF -- "$want" <<< "$OUT"; then
        bad "$dev refused for the wrong reason; wanted '$want', got: $(grep -E 'REFUSED|->' <<< "$OUT" | tail -2 | tr '\n' '|')"
    elif [ -s "$DDLOG" ]; then
        bad "$dev refusal still invoked dd: $(cat "$DDLOG")"
    else
        ok "$dev refused: $want"
    fi
}

echo "== every dangerous target is refused, for its own reason =="
# sda is caught by size on the real host; open that gate so the deeper ones
# have to fire on their own rather than being short-circuited.
refused "$DEV/sda" "too large for a card"
refused "$DEV/sda" "denylisted label 'BACKUP-VOL-A'" CZ_FLASH_MAX_BYTES=999999999999
refused "$DEV/sda" "sysfs removable=0" \
    CZ_FLASH_MAX_BYTES=999999999999 CZ_FLASH_DENY_LABELS= CZ_FLASH_DENY_SERIALS=
refused "$DEV/sdb" "empty reader slot (0 bytes)"
refused "$DEV/sdd" "denylisted label 'BACKUP-VOL-A'"
refused "$DEV/sde" "sysfs removable=0"
refused "$DEV/sdf" "read-only / write-protect engaged"
refused "$DEV/sdg" "internal nvme disk"
refused "$DEV/sdh" "holds a system mount"
refused "$DEV/sdi" "denylisted serial SERIAL00000001"
refused "$DEV/nvme0n1" "internal nvme disk" CZ_FLASH_MAX_BYTES=999999999999
refused "$DEV/sdc1"    "is not a whole disk"

echo ""
echo "== a probe that cannot be read is a refusal, not a pass =="
# Regression: lsblk -l with -r exits 1 ("mutually exclusive arguments") and the
# empty result looked like "no denylisted labels, nothing mounted".
OUT="$(CZ_FLASH_MAX_BYTES=999999999999 LSBLK_FAIL_COL=LABEL \
        bash "$FC" --device "$DEV/sdd" --image "$IMG_MATCH" --allow-mismatch 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] && grep -q "UNREADABLE labels" <<< "$OUT"; then
    ok "unreadable LABEL -> refused (denylist cannot be bypassed by a failed probe)"
else
    bad "unreadable LABEL did not refuse (rc=$RC): $OUT"
fi

OUT="$(LSBLK_FAIL_COL=MODEL bash "$FC" --device "$DEV/sdc" --image "$IMG_MATCH" --allow-mismatch 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then
    ok "unreadable MODEL is non-fatal (cosmetic column, falls back to '?')"
else
    bad "unreadable MODEL should not block a valid card (rc=$RC)"
fi

echo ""
echo "== the valid card is accepted, and a dry run writes nothing =="
: > "$DDLOG"
run --device "$DEV/sdc" --image "$IMG_MATCH" --allow-mismatch
if [ "$RC" -ne 0 ]; then
    bad "valid card sdc was refused (rc=$RC): $OUT"
elif ! grep -q "CANDIDATE" <<< "$OUT"; then
    bad "sdc not reported as CANDIDATE"
elif ! grep -q "DRY RUN" <<< "$OUT"; then
    bad "sdc run did not stop at DRY RUN"
elif [ -s "$DDLOG" ]; then
    bad "dry run invoked dd: $(cat "$DDLOG")"
elif ! grep -q "bootfs,rootfs" <<< "$OUT"; then
    bad "sdc labels not read (label probe regressed)"
elif ! grep -q "/media/cvwong/bootfs" <<< "$OUT"; then
    bad "sdc mount not reported (mount probe regressed)"
else
    ok "sdc accepted as CANDIDATE, labels and mount read, dry run wrote nothing"
fi

echo ""
echo "== survey classifies the whole set =="
run --survey
# Pair each device line with its verdict, so "is a candidate" is per-device
# rather than a count that shifts when a synthetic card is added.
CANDIDATES="$(awk '/^  \// {dev=$1} /-> CANDIDATE/ {n=split(dev,a,"/"); print a[n]}' <<< "$OUT" | sort | paste -sd' ' -)"
DANGEROUS_CANDIDATES="$(awk '/^  \// {dev=$1} /-> CANDIDATE/ {n=split(dev,a,"/"); print a[n]}' <<< "$OUT" \
    | grep -Ex 'sda|sdb|sdd|sde|sdf|sdg|sdh|sdi|nvme0n1' || true)"
if [ "$RC" -ne 0 ]; then
    bad "--survey exited $RC"
elif [ -n "$DANGEROUS_CANDIDATES" ]; then
    bad "--survey offered dangerous device(s) as candidates: $DANGEROUS_CANDIDATES"
elif [ "$CANDIDATES" != "sdc sdz" ]; then
    bad "--survey candidate set was '$CANDIDATES', expected 'sdc sdz'"
else
    ok "--survey offers only the two genuine cards (sdc, sdz) and no backup/system disk"
fi

echo ""
echo "== image must fit the card =="
# sdz is a 1 MiB "card" that passes every other gate, so this isolates the fit check.
BIG="$WORK/deploy/2026-11-29-x-${HEAD7}-lite.img"
head -c 2097152 /dev/zero > "$BIG"
OUT="$(bash "$FC" --device "$DEV/sdz" --image "$BIG" --allow-mismatch 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] && grep -q "does not fit" <<< "$OUT"; then
    ok "image larger than the card is refused"
else
    bad "oversized image not refused (rc=$RC)"
fi

echo ""
echo "== stale image guard =="
OUT="$(bash "$FC" --device "$DEV/sdc" --image "$IMG_STALE" 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] && grep -q "stale image" <<< "$OUT"; then
    ok "image built from a different commit than HEAD is refused"
else
    bad "stale image not refused (rc=$RC)"
fi
OUT="$(bash "$FC" --device "$DEV/sdc" --image "$IMG_STALE" --allow-mismatch 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && grep -q "DRY RUN" <<< "$OUT"; then
    ok "--allow-mismatch overrides the stale-image guard"
else
    bad "--allow-mismatch did not override (rc=$RC)"
fi

echo ""
echo "== the write path verifies, and fails loudly on a mismatch =="
: > "$DDLOG"
run --device "$DEV/sdc" --image "$IMG_MATCH" --allow-mismatch --yes
if [ "$RC" -ne 0 ]; then
    bad "--yes on a valid card failed (rc=$RC): $OUT"
elif ! grep -q "WRITE $IMG_MATCH -> $DEV/sdc" "$DDLOG"; then
    bad "dd was not called with the right image and target: $(cat "$DDLOG")"
elif ! grep -q "MBR disk identifier matches" <<< "$OUT"; then
    bad "verification did not report a matching MBR identifier"
elif ! grep -q "partition table (64 bytes) matches" <<< "$OUT"; then
    bad "verification did not report a matching partition table"
else
    ok "--yes wrote to the card and verified the MBR identifier + partition table"
fi

: > "$DDLOG"
OUT="$(DD_CORRUPT=1 bash "$FC" --device "$DEV/sdc" --image "$IMG_MATCH" --allow-mismatch --yes 2>&1)"; RC=$?
if [ "$RC" -ne 0 ] && grep -q "verification failed" <<< "$OUT"; then
    ok "a card whose bytes differ fails verification instead of reporting success"
else
    bad "corrupt write was not detected (rc=$RC): $(grep -E '✓|✗|Done' <<< "$OUT" | tr '\n' '|')"
fi

echo ""
if [ "$fail" -eq 0 ]; then
    echo "all flash-card guard tests passed"
else
    echo "SOME flash-card guard tests FAILED"
fi
exit "$fail"
