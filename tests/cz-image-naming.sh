#!/bin/bash
# Tests for the deploy image filename and the release version that feeds it.
#
# IMG_DATE is date-only, so every build on the same day produced the same
# filename and silently overwrote the previous image: three builds on 2026-11-27
# all wrote 2026-11-27-cardputerzero-v5-console-lite.img and only the last
# survived, which made "flash the newest one" a timestamp guess. The commit hash
# is now part of the name so different commits coexist.
#
# IMG_NAME additionally carries a %v placeholder that build.sh substitutes with
# the tracked VERSION file, and WORK_NAME is derived BEFORE that substitution so
# the build cache does not move when the version is bumped.
#
# The naming lines are extracted from build.sh and evaluated, so this exercises
# the real code rather than a hand-copied approximation of it.
# Run: bash tests/cz-image-naming.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
BUILD="$REPO/build.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

# Extract the real block: from the version read through the archive name.
NAME_LINES=$(sed -n '/^export CZ_VERSION=/,/^export ARCHIVE_FILENAME=/p' "$BUILD")
[ -n "$NAME_LINES" ] || { echo "FAIL: could not extract the naming block from build.sh"; exit 1; }

TEMPLATE='cardputerzero-%v-console'

resolve() { # $1=hash $2=date $3=VERSION contents $4=IMG_NAME
    (                              # prints IMG_FILENAME / WORK_NAME / IMG_NAME / ARCHIVE_FILENAME
        BASE_DIR="$WORK"
        printf '%s\n' "$3" > "$BASE_DIR/VERSION"
        IMG_NAME="$4"
        IMG_SUFFIX=-lite
        IMG_DATE="$2"
        GIT_HASH="$1"
        unset IMG_FILENAME ARCHIVE_FILENAME CZ_VERSION WORK_NAME IMG_NAME_GLOB
        eval "$NAME_LINES" || exit 1
        printf '%s\n%s\n%s\n%s\n%s\n' "$IMG_FILENAME" "$WORK_NAME" "$IMG_NAME" \
            "$ARCHIVE_FILENAME" "$IMG_NAME_GLOB"
    )
}
field() { printf '%s\n' "$1" | sed -n "${2}p"; }

A=a3bf5c36e265e7b5151472a3927ed62e546f0174
B=bcda727b840378cd51d7c298f43fdbf88ca2616c
D=2026-11-27

R=$(resolve "$A" "$D" 1.0 "$TEMPLATE"); rc=$?
[ "$rc" = 0 ] || { echo "FAIL: the naming block exited $rc"; exit 1; }
NA=$(field "$R" 1); WA=$(field "$R" 2); IA=$(field "$R" 3); AA=$(field "$R" 4)
GA=$(field "$R" 5)
NB=$(field "$(resolve "$B" "$D" 1.0 "$TEMPLATE")" 1)
RC=$(resolve "$A" "$D" 1.1 "$TEMPLATE")
NC=$(field "$RC" 1)
GC=$(field "$RC" 5)
WC=$(field "$(resolve "$A" "$D" 1.1 "$TEMPLATE")" 2)

echo "=== the version is in the filename ==="
printf '  %s\n' "${NA}-lite.img"
case "$NA" in "$D-cardputerzero-1.0-console-${A:0:7}"*)
    ok "reads date-cardputerzero-<version>-console-<hash>" ;;
    *) bad "unexpected name: $NA" ;; esac
case "$NA" in *%v*) bad "a literal %v survived into the filename: $NA" ;;
    *) ok "no literal %v left in the filename" ;; esac
case "$IA" in *%v*) bad "IMG_NAME still holds %v: the prune globs and SBOM name would match nothing" ;;
    *) ok "IMG_NAME is resolved, so the prune globs still match ($IA)" ;; esac
case "$NA" in *--*) bad "placeholder left a double dash: $NA" ;;
    *) ok "no double dash where %v was substituted" ;; esac

echo "=== the commit hash still distinguishes builds ==="
case "$NA" in *"${A:0:7}"*) ok "carries the short hash ${A:0:7}" ;;
    *) bad "no hash in $NA" ;; esac
[ "$NA" != "$NB" ] && ok "two commits on the SAME date and version differ" \
    || bad "same-date builds still collide: $NA"
[ "$(resolve "$A" "$D" 1.0 "$TEMPLATE" | sed -n 1p)" = "$NA" ] \
    && ok "same commit is idempotent - a rebuild replaces only its own output" \
    || bad "same commit produced a different name"
[ "$(resolve "$A" 2026-11-28 1.0 "$TEMPLATE" | sed -n 1p)" != "$NA" ] \
    && ok "a different date still distinguishes too" || bad "date no longer part of the name"

echo "=== a version bump renames the artifact but not the cache ==="
[ "$NA" != "$NC" ] && ok "1.0 and 1.1 give different filenames" \
    || bad "the version does not reach the filename: $NA vs $NC"
[ "$WA" = "$WC" ] && ok "WORK_NAME is version-independent: $WA" \
    || bad "WORK_NAME moved with the version ($WA vs $WC): every bump would discard the stage caches"
[ "$WA" = "cardputerzero-console" ] && ok "WORK_NAME is the squeezed template ($WA)" \
    || bad "WORK_NAME is '$WA', expected cardputerzero-console"
case "$WA" in *%v*|*--*) bad "WORK_NAME kept the placeholder or a double dash: $WA" ;;
    *) ok "WORK_NAME has no placeholder and no double dash" ;; esac
grep -q '^export WORK_DIR=.*\${WORK_NAME}' "$BUILD" \
    && ok "build.sh keys WORK_DIR off WORK_NAME" \
    || bad "WORK_DIR is not derived from WORK_NAME - the cache would still follow the version"

echo "=== the prune globs are version-independent ==="
# prerun.sh and 05-finalise scan for stale artifacts. Scoped to the RESOLVED
# IMG_NAME they only ever match the current version, so each bump orphaned the
# previous release's images instead of pruning them.
[ "$GA" = "cardputerzero-*-console" ] \
    && ok "IMG_NAME_GLOB is the template with * where %v was: $GA" \
    || bad "IMG_NAME_GLOB is '$GA', expected cardputerzero-*-console"
[ "$GA" = "$GC" ] && ok "the glob does not change with the version" \
    || bad "IMG_NAME_GLOB moved with the version ($GA vs $GC): a bump would orphan artifacts"
GL=$(grep -n '^IMG_NAME_GLOB=' "$BUILD" | head -1 | cut -d: -f1)
RL2=$(grep -nF 'IMG_NAME="${IMG_NAME//\%v/$CZ_VERSION}"' "$BUILD" | head -1 | cut -d: -f1)
if [ -n "$GL" ] && [ -n "$RL2" ] && [ "$GL" -lt "$RL2" ]; then
    ok "IMG_NAME_GLOB is derived at line $GL, before IMG_NAME is resolved at $RL2"
else
    bad "ordering wrong (glob at ${GL:-none}, resolve at ${RL2:-none}): the glob would carry the version"
fi
for f in "$HERE/../export-image/prerun.sh" "$HERE/../export-image/05-finalise/01-run.sh"; do
    label="$(basename "$(dirname "$f")")/$(basename "$f")"
    grep -qF '${IMG_NAME_GLOB:-$IMG_NAME}' "$f" \
        && ok "$label scans with the version-independent glob" \
        || bad "$label still scans with the version-scoped IMG_NAME"
done
# Both scans fall back to IMG_NAME when the glob is unset, so a missing export
# would degrade SILENTLY to version-scoped matching rather than fail.
grep -E '^export ' "$BUILD" | grep -q 'IMG_NAME_GLOB' \
    && ok "IMG_NAME_GLOB is exported, so the stage scripts actually receive it" \
    || bad "IMG_NAME_GLOB is not exported: both scans would silently fall back to IMG_NAME"

echo "=== the archive name follows ==="
case "$AA" in *"image_${D}-cardputerzero-1.0-console-${A:0:7}"*)
    ok "archive carries date, version and hash: $AA" ;;
    *) bad "unexpected archive name: $AA" ;; esac
[ "$(field "$(resolve "$B" "$D" 1.0 "$TEMPLATE")" 4)" != "$AA" ] \
    && ok "archives do not collide either" || bad "archives collide: $AA"

echo "=== a malformed VERSION must be refused, not silently named ==="
for v in 1 1.0.1 v1.0 1. '' '1.0-rc1'; do
    if resolve "$A" "$D" "$v" "$TEMPLATE" >/dev/null 2>&1; then
        bad "VERSION '$v' was accepted"
    else
        ok "VERSION '$v' is rejected"
    fi
done
for v in 1.0 10.2 1.10; do
    resolve "$A" "$D" "$v" "$TEMPLATE" >/dev/null 2>&1 \
        && ok "VERSION '$v' is accepted" || bad "VERSION '$v' was rejected"
done

echo "=== GIT_HASH must exist before the filename is built ==="
# It used to be exported ~35 lines below IMG_FILENAME, so referencing it there
# would have expanded to an empty string and silently produced a trailing dash.
GL=$(grep -n '^export GIT_HASH=' "$BUILD" | head -1 | cut -d: -f1)
FL=$(grep -n '^export IMG_FILENAME=' "$BUILD" | head -1 | cut -d: -f1)
VL=$(grep -n '^export CZ_VERSION=' "$BUILD" | head -1 | cut -d: -f1)
if [ -n "$GL" ] && [ -n "$FL" ] && [ "$GL" -lt "$FL" ]; then
    ok "GIT_HASH at line $GL precedes IMG_FILENAME at $FL"
else
    bad "ordering wrong: GIT_HASH=$GL IMG_FILENAME=$FL - the hash would expand empty"
fi
if [ -n "$VL" ] && [ "$VL" -lt "$FL" ]; then
    ok "CZ_VERSION at line $VL precedes IMG_FILENAME at $FL"
else
    bad "ordering wrong: CZ_VERSION=$VL IMG_FILENAME=$FL - the version would expand empty"
fi
[ "$(grep -c '^export GIT_HASH=' "$BUILD")" = 1 ] && ok "GIT_HASH exported exactly once" \
    || bad "GIT_HASH exported $(grep -c '^export GIT_HASH=' "$BUILD") times"

echo
if [ "$fail" = 0 ]; then echo "CZ-IMAGE-NAMING OK"; else echo "CZ-IMAGE-NAMING PROBLEM"; exit 1; fi
