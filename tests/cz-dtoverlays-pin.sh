#!/bin/bash
# Tests that the m5stack-linux-dtoverlays source is pinned to a commit.
#
# The build used to `git clone --depth=1` upstream main and compile whatever it
# found. That tree supplies the panel, keypad, audio, IMU and battery drivers and
# the overlays that land in /boot/firmware, so an upstream push could change what
# every later image ships - a different st7789v panel driver means a blank LCD,
# and nothing in the build output would have said the source had moved. The only
# record was /etc/cardputerzero-dtoverlays.commit, written *after* the clone, so
# it documented the surprise rather than preventing it.
#
# The pin is a3fd3e83, main as of the 2026-11-30 image, which boots on real
# hardware. Changing it is meant to be a deliberate commit that also changes this
# file, so that the two cannot drift apart silently.
# Run: bash tests/cz-dtoverlays-pin.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="$HERE/../stage2/05-cardputerzero/01-run.sh"
PIN=a3fd3e83c0247e16e194e7e40f7fc1f5be933dd4
REPO=m5stack-linux-dtoverlays

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

echo "=== the source is pinned to a specific commit ==="
grep -qE "^DTOVERLAYS_COMMIT=[0-9a-f]{40}$" "$RUN" \
    && ok "a full 40-hex commit is assigned to DTOVERLAYS_COMMIT" \
    || bad "no DTOVERLAYS_COMMIT=<40 hex> assignment - the build tracks a moving branch"
grep -qF "DTOVERLAYS_COMMIT=$PIN" "$RUN" \
    && ok "pinned to $PIN (the hardware-verified 2026-11-30 source)" \
    || bad "the pin is not $PIN; if this is deliberate, update PIN here in the same commit"

echo "=== nothing clones an unpinned branch any more ==="
# A `git clone` of this repo defaults to upstream's HEAD, which is exactly the
# moving target the pin exists to remove - with or without --depth=1.
if grep -n 'git clone' "$RUN" | grep -q "$REPO"; then
    bad "a git clone of $REPO is back: $(grep -n 'git clone' "$RUN" | grep "$REPO")"
else
    ok "no git clone of $REPO"
fi
grep -qF 'fetch --depth=1 origin "$DTOVERLAYS_COMMIT"' "$RUN" \
    && ok "fetches the pinned commit shallowly, by SHA" \
    || bad "not fetching by SHA - the pin is not what gets checked out"
grep -qF 'checkout -q -b dtoverlays-pinned FETCH_HEAD' "$RUN" \
    && ok "checks the pin out onto a named branch" \
    || bad "no checkout of FETCH_HEAD, or it was left detached"

echo "=== the build fails loudly rather than compiling the wrong source ==="
# set -e is what turns a refused fetch (a force-pushed, now-unreachable pin) into
# a failed build. Assert it precedes the fetch rather than merely existing.
sete_line=$(grep -nx 'set -e' "$RUN" | head -1 | cut -d: -f1)
fetch_line=$(grep -n 'fetch --depth=1' "$RUN" | head -1 | cut -d: -f1)
if [ -n "$sete_line" ] && [ -n "$fetch_line" ] && [ "$sete_line" -lt "$fetch_line" ]; then
    ok "set -e (line $sete_line) is in effect before the fetch (line $fetch_line)"
else
    bad "set -e does not precede the fetch: a failed fetch would not stop the build (set -e=$sete_line fetch=$fetch_line)"
fi
grep -qF '!= "$DTOVERLAYS_COMMIT"' "$RUN" \
    && ok "the checked-out commit is compared against the pin" \
    || bad "no mismatch guard - a checkout that ignored the pin would pass"
grep -qF '/etc/cardputerzero-dtoverlays.commit' "$RUN" \
    && ok "still records the built source for field diagnosis" \
    || bad "the recorded commit file is gone"

echo "=== the unpinned Gist download stays blocked ==="
# Upstream's config_setup target curls /opt/rpi-config.py from a Gist if that file
# is absent. Pre-installing our copy is what prevents an unpinned fetch at build
# time, so it has to happen before `make config_setup` runs.
gist_guard=$(grep -n 'files/rpi-config.py' "$RUN" | head -1 | cut -d: -f1)
config_setup=$(grep -n 'make .*config_setup' "$RUN" | head -1 | cut -d: -f1)
if [ -n "$gist_guard" ] && [ -n "$config_setup" ] && [ "$gist_guard" -lt "$config_setup" ]; then
    ok "/opt/rpi-config.py is installed (line $gist_guard) before config_setup runs (line $config_setup)"
else
    bad "rpi-config.py is not installed before config_setup - the build would curl the unpinned Gist"
fi

echo
if [ "$fail" = 0 ]; then echo "CZ-DTOVERLAYS-PIN OK"; else echo "CZ-DTOVERLAYS-PIN PROBLEM"; exit 1; fi
