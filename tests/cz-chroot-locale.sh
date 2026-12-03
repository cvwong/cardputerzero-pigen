#!/bin/bash
# Tests that the chroot pins a locale the trimmed image actually has.
#
# on_chroot enters the rootfs with `capsh`, which passes the host environment
# straight through. stage2/07-trim keeps only en_US (plus C.UTF-8) to save ~180MB
# of /usr/share/locale, so a host LANG the image lacks - en_GB.UTF-8 on this build
# workstation - made every perl run inside print "Setting locale failed ...
# Falling back to the standard locale ("C")". update-initramfs in
# export-image/05-finalise did it on every build, burying a wall of noise in the
# build output ahead of the lines that actually matter.
#
# Verified in the built rootfs rather than assumed: with LANG=en_GB.UTF-8 alone,
# perl warns and LC_ALL arrives empty inside the chroot; prefixing capsh with
# LC_ALL=C.UTF-8 silences it and arrives inside as LC_ALL=C.UTF-8.
# Run: bash tests/cz-chroot-locale.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
COMMON="$ROOT/scripts/common"
TRIM="$ROOT/stage2/07-trim/01-run.sh"
BUILD="$ROOT/build.sh"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

# Strip comments before matching: the block above the pinned line explains the
# defect in prose and therefore contains the strings a naive grep would flag.
CODE=$(grep -v '^[[:space:]]*#' "$COMMON")

echo "=== the chroot pins a locale ==="
printf '%s\n' "$CODE" | grep -qE '^[[:space:]]*LC_ALL=C\.UTF-8 capsh .*--chroot=' \
    && ok "the --chroot capsh call is prefixed with LC_ALL=C.UTF-8" \
    || bad "the chroot capsh has no LC_ALL pin - the host LANG leaks in and perl warns"
printf '%s\n' "$CODE" | grep -qE '^[[:space:]]*capsh .*--chroot=' \
    && bad "an unpinned --chroot capsh call is still present" \
    || ok "no unpinned --chroot capsh call remains"

echo "=== it is C.UTF-8, not plain C ==="
# Plain C would also silence the warning, but it drops UTF-8 semantics for every
# script that runs in the chroot. C.UTF-8 is always present: glibc has carried it
# built in since 2.35 and the image ships /usr/lib/locale/C.utf8.
printf '%s\n' "$CODE" | grep -qE '^[[:space:]]*LC_ALL=C capsh' \
    && bad "pinned to plain C - UTF-8 semantics would be lost inside the chroot" \
    || ok "not pinned to plain C"

echo "=== the pin is at the chroot boundary, not global ==="
# Exporting LC_ALL from build.sh would also change host-side tool behaviour
# (sort order, dpkg output) for no reason; the leak is only into the chroot.
grep -qE '^[[:space:]]*export (LC_ALL|LANG)=' "$BUILD" \
    && bad "build.sh exports LC_ALL/LANG globally - host-side tools lose the user's locale" \
    || ok "build.sh does not export LC_ALL/LANG"
# The bootstrap capsh runs debootstrap before the rootfs has any locale at all and
# never warned, so it is deliberately left alone; pinning it would be untested.
printf '%s\n' "$CODE" | grep -qE '^[[:space:]]*LC_ALL=[^ ]* capsh .*BOOTSTRAP_CMD' \
    && bad "the bootstrap capsh was pinned too - that path was never verified" \
    || ok "the bootstrap capsh is left as upstream ships it"

echo "=== the cause still holds: the image's locale set really is trimmed ==="
grep -qF '/usr/share/locale/*' "$TRIM" \
    && ok "07-trim still prunes /usr/share/locale (so the host locale is absent)" \
    || bad "07-trim no longer prunes locales - re-check whether this pin is still needed"
grep -qF 'en_US|en)' "$TRIM" \
    && ok "and still keeps en_US/en" \
    || bad "the kept-locale list changed - C.UTF-8 is unaffected but re-read the comment"
# C.UTF-8 lives in /usr/lib/locale, not /usr/share/locale. Pruning the latter is
# the point of the trim; pruning the former would remove the locale we pin to.
grep -qF '/usr/lib/locale' "$TRIM" \
    && bad "07-trim touches /usr/lib/locale, which holds the C.utf8 we pin to" \
    || ok "07-trim leaves /usr/lib/locale alone, so C.UTF-8 survives the trim"

echo
if [ "$fail" = 0 ]; then echo "CZ-CHROOT-LOCALE OK"; else echo "CZ-CHROOT-LOCALE PROBLEM"; exit 1; fi
