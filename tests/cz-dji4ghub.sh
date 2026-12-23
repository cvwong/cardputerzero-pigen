#!/bin/bash
# Test the vendored dj4ghub integration on the Cardputer Zero image: the
# launcher entry, the pinned sources, and the build wiring that installs them.
#
# Deliberately static: nothing here imports or executes the vendored Python
# (the same rule tests/cz-recon.sh follows - freshly vendored code should not
# run on the build host silently). The front end's own behaviour is covered by
# dj4ghub's test suite; this test guards the image-side contract.
#
# dji4ghub.py is LOCALLY PATCHED (per-key timeouts for the two long actions),
# so the pin below is the patched blob and one section asserts the patch itself
# - the same arrangement tests/cz-recon.sh uses for i18n.py. dji4g stays
# verbatim here and is patched at build time by 01-run.sh.
# Run: bash tests/cz-dji4ghub.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
FEAT="$HERE/../stage2/06-cpz-features"
FILES="$FEAT/files"
APP_SRC="$FILES/dji4ghub-src"
BACK_SRC="$FILES/dji4g-src"
LAUNCHER="$FILES/cz-menu-theme"
WRAPPER="$FILES/dji4ghub"
INSTALL="$FEAT/01-run.sh"
PKGS="$FEAT/00-packages"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

for f in "$APP_SRC/dji4ghub.py" "$APP_SRC/LICENSE" "$APP_SRC/UPSTREAM" \
         "$APP_SRC/99-dji4g-hub.rules" "$BACK_SRC/dji4g" "$BACK_SRC/LICENSE" \
         "$BACK_SRC/UPSTREAM" "$LAUNCHER" "$WRAPPER" "$INSTALL" "$PKGS"; do
    [ -r "$f" ] || { echo "FAIL: missing $f"; exit 1; }
done

echo "=== the vendored sources are the pinned upstream ==="
check_sha() { # check_sha <dir> <file> <want>
    local got
    got=$(sha256sum "$1/$2" 2>/dev/null | cut -d' ' -f1)
    [ "$got" = "$3" ] && ok "$2 matches the pinned blob" \
        || bad "$2 does not match the pin (got ${got:-missing})"
}
DJI4GHUB_COMMIT=d6c045ab23bb63f44ac609109f9ed3c8d2d3a145
DJI4G_COMMIT=b90d5fac2f84ac031ffd14ed7c1f3206a5c0f63c
# dji4ghub.py is LOCALLY PATCHED, not upstream verbatim: both menus give
# `connect` and `debug connectivity` their own timeouts (see the patch section
# below and UPSTREAM). This pin is the patched blob, so it still catches any
# later accidental edit or re-vendor. Upstream's was 16923a35b0d8...cb41790.
check_sha "$APP_SRC"  dji4ghub.py b4f42fa620188bd8e683b9c9f39f9f67d5f12a1386cd73dabb28d27dbff3af6f
check_sha "$APP_SRC"  LICENSE     0dabdcd5266e4f19ff47489154ee93cbc07e2efc6db06cd8520cbb53d44e4d3f
check_sha "$BACK_SRC" dji4g       530cffe20af3b5df742a9741cb2ded5dbeffe2dfa8926e9910bdcfdcecea5240
check_sha "$BACK_SRC" LICENSE     d5cc4e65a7b0ab95080cf8b0f89b61459a57f765dfdbbad619de40fb7ec29a7c
grep -qF "$DJI4GHUB_COMMIT" "$APP_SRC/UPSTREAM" \
    && ok "dj4ghub UPSTREAM records the pinned commit" \
    || bad "dj4ghub UPSTREAM does not name $DJI4GHUB_COMMIT"
grep -qF "$DJI4G_COMMIT" "$BACK_SRC/UPSTREAM" \
    && ok "dji4g UPSTREAM records the pinned commit" \
    || bad "dji4g UPSTREAM does not name $DJI4G_COMMIT"
# dji4g is the one file that is not shipped verbatim: the build applies
# dj4ghub's patch to it. UPSTREAM must say so, or the hash above reads as if the
# patched backend came straight from upstream.
grep -q 'patch_dji4g_source' "$BACK_SRC/UPSTREAM" \
    && ok "dji4g UPSTREAM notes the build-time patch" \
    || bad "dji4g UPSTREAM does not mention the build-time patch"

echo "=== the front end targets this launcher and has a compact entry point ==="
grep -qF 'CARD_LAUNCHER = Path("/usr/local/bin/cz-menu-theme")' "$APP_SRC/dji4ghub.py" \
    && ok "dji4ghub patches /usr/local/bin/cz-menu-theme" \
    || bad "dji4ghub does not target the installed launcher path"
grep -qF 'CARD_LAUNCHER_MARKER = "DJI4GHUB_LAUNCHER"' "$APP_SRC/dji4ghub.py" \
    && ok "dji4ghub uses the DJI4GHUB_LAUNCHER marker" \
    || bad "dji4ghub marker changed - update the launcher marker too"
grep -qF 'd|D) need dji4ghub && dji4ghub compact' "$APP_SRC/dji4ghub.py" \
    && ok "dji4ghub's own patch adds the d key we ship" \
    || bad "dji4ghub no longer adds the expected d key entry"

echo "=== the two long dji4g actions get their own timeout (LOCAL PATCH) ==="
# Upstream ran every menu key through run_dji4g's 60 s default. `connect` ends
# in a dhclient lease plus a ping and a curl probe, and `debug connectivity` is
# a 15-step sweep that repeats the same bring-up; the vendored dji4g puts the
# worst cases at ~85 s and ~100 s, so at 60 s both reported "command timed out"
# on a working setup - and subprocess.run then killed sudo while the root-owned
# dji4g underneath it kept running.
grep -qF 'DEFAULT_KEY_TIMEOUT = 60.0' "$APP_SRC/dji4ghub.py" \
    && ok "the short keys keep the upstream 60 s bound" \
    || bad "DEFAULT_KEY_TIMEOUT is gone: the short keys lost their bound"
kt=$(grep -oE 'KEY_TIMEOUTS: dict\[str, float\] = \{[^}]*\}' "$APP_SRC/dji4ghub.py")
case "$kt" in
    *'"1": 180.0'*'"7": 240.0'*)
        ok "connect gets 180 s and the diagnostic 240 s (~2x the measured worst case)" ;;
    *) bad "KEY_TIMEOUTS is not {\"1\": 180.0, \"7\": 240.0} (got ${kt:-nothing})" ;;
esac
grep -qF 'result = run_dji4g(args, timeout=key_timeout(key))' "$APP_SRC/dji4ghub.py" \
    && ok "the compact menu (what the panel runs) passes the per-key timeout" \
    || bad "compact_menu no longer passes key_timeout(key)"
grep -qF 'result = run_dji4g(args, timeout=key_timeout(choice))' "$APP_SRC/dji4ghub.py" \
    && ok "the CLI menu passes the per-key timeout" \
    || bad "menu_loop no longer passes key_timeout(choice)"
# The regression that matters: a re-vendored dji4ghub.py brings the bare calls
# back. run_dji4g_checked and run_dji4g_at forward an explicit timeout, so after
# the patch nothing may call run_dji4g(args) with no timeout at all.
bare=$(grep -c 'run_dji4g(args)$' "$APP_SRC/dji4ghub.py")
[ "$bare" = 0 ] \
    && ok "no menu action is left on the bare 60 s default" \
    || bad "$bare action(s) still call run_dji4g(args) with no timeout"
# The panel shows no progress while the child runs, so both long keys announce
# themselves - on one line, inside the 53-column console.
nh=0
while IFS= read -r h; do
    nh=$((nh + 1))
    if [ "${#h}" -le 51 ]; then ok "hint fits the console (${#h} cols): $h"
    else bad "hint is ${#h} cols, too wide for the 53-column console: $h"; fi
done < <(sed -n '/^KEY_TIMEOUT_HINTS/,/^}/p' "$APP_SRC/dji4ghub.py" \
         | grep -oE '"\([^"]*\)"' | tr -d '"')
[ "$nh" = 2 ] && ok "both long keys say how long they may take" \
    || bad "expected 2 timeout hints, found $nh"
n=$(grep -c 'LOCAL PATCH (CardputerZero)' "$APP_SRC/dji4ghub.py")
[ "$n" -ge 3 ] && ok "the patch is marked in the file ($n LOCAL PATCH comments)" \
    || bad "expected >=3 LOCAL PATCH comments, found $n"
grep -qF 'LOCALLY PATCHED' "$APP_SRC/UPSTREAM" \
    && grep -qF 'b4f42fa620188bd8e683b9c9f39f9f67d5f12a1386cd73dabb28d27dbff3af6f' "$APP_SRC/UPSTREAM" \
    && grep -qF '16923a35b0d837c19b76e29ad10a511cb413b7dce0473b259734c8680cb41790' "$APP_SRC/UPSTREAM" \
    && grep -q 'Local patch to dji4ghub.py' "$APP_SRC/UPSTREAM" \
    && ok "UPSTREAM records both blobs and documents the patch" \
    || bad "UPSTREAM does not document dji4ghub.py as patched with both blob hashes"

echo "=== launcher: key d opens dji4ghub compact ==="
grep -qF 'd|D) need dji4ghub && dji4ghub compact ;;  # DJI4GHUB_LAUNCHER' "$LAUNCHER" \
    && ok "main loop dispatches d|D) to dji4ghub compact, marked for dj4ghub" \
    || bad "launcher has no marked d|D) DJI 4G branch"
grep -qF 'd for DJI 4G' "$LAUNCHER" \
    && ok "hint line advertises the d key" \
    || bad "hint line does not advertise the d key"
bash -n "$LAUNCHER" 2>/dev/null \
    && ok "launcher parses (bash -n)" \
    || bad "launcher does not parse"

echo "=== build wiring ==="
grep -qF 'files/dji4ghub "${ROOTFS_DIR}/usr/local/bin/dji4ghub"' "$INSTALL" \
    && ok "wrapper installed to /usr/local/bin/dji4ghub" \
    || bad "wrapper install line missing"
grep -qF 'files/dji4ghub-src/dji4ghub.py' "$INSTALL" \
    && grep -qF '${ROOTFS_DIR}/opt/dji4g-hub/dji4ghub.py' "$INSTALL" \
    && ok "dji4ghub.py installed under /opt/dji4g-hub (upstream's APP_DIR)" \
    || bad "dji4ghub.py is not installed to /opt/dji4g-hub"
grep -qF 'files/dji4g-src/dji4g "${ROOTFS_DIR}/usr/local/bin/dji4g"' "$INSTALL" \
    && ok "dji4g backend installed to /usr/local/bin/dji4g" \
    || bad "dji4g backend install line missing"
grep -qF 'files/dji4ghub-src/99-dji4g-hub.rules' "$INSTALL" \
    && grep -qF '${ROOTFS_DIR}/etc/udev/rules.d/99-dji4g-hub.rules' "$INSTALL" \
    && ok "AT-port udev rule installed" \
    || bad "AT-port udev rule is not installed"
grep -q 'patch_dji4g_source' "$INSTALL" \
    && ok "build applies dj4ghub's dji4g source patch" \
    || bad "build never patches dji4g"
grep -q '^exec /usr/bin/python3 /opt/dji4g-hub/dji4ghub.py "\$@"' "$WRAPPER" \
    && ok "wrapper execs the installed toolkit" \
    || bad "wrapper does not exec /opt/dji4g-hub/dji4ghub.py"

for p in socat isc-dhcp-client dnsmasq-base nftables; do
    grep -qx "$p" "$PKGS" \
        && ok "$p is declared in 00-packages" \
        || bad "$p is not declared in 00-packages"
done
# ModemManager is purged in stage2/01-sys-tweaks; if that ever changes it would
# take the dongle's AT ports away from dji4g.
grep -qE '(^|[[:space:]])modemmanager-([[:space:]]|$)' \
    "$HERE/../stage2/01-sys-tweaks/00-packages" \
    && ok "ModemManager stays purged" \
    || bad "modemmanager- is gone: ModemManager would grab the AT ports"

echo "=== the build-time dji4g patch has anchors to match (static) ==="
# patch_dji4g_source matches these three definitions by regex and returns the
# text UNCHANGED when one is missing, so a re-vendored dji4g would otherwise
# reach the image unpatched and only fail later, inside the chroot. Counted
# rather than merely present: each regex takes the first match, and the pinned
# blob defines each exactly once. Nothing here executes the vendored code.
for fn in 'find_at_port() {' '_at_send_raw() {' '_at_send_sms() {'; do
    n=$(grep -cF "$fn" "$BACK_SRC/dji4g")
    [ "$n" = 1 ] && ok "dji4g defines '$fn' exactly once" \
        || bad "dji4g defines '$fn' $n times; the patch regex expects exactly 1"
done
grep -qF 'for port in /dev/ttyUSB*; do' "$BACK_SRC/dji4g" \
    && ok "find_at_port still scans /dev/ttyUSB* (the AT_PORT_ORDER anchor)" \
    || bad "find_at_port's scan loop changed: _patch_scan_order would no-op"
# dji4g-src/UPSTREAM promises these static checks and says plainly that the
# test does not run the patch. Keep the doc and the test from drifting apart.
grep -qF '_at_send_raw' "$BACK_SRC/UPSTREAM" \
    && grep -qiF 'statically' "$BACK_SRC/UPSTREAM" \
    && ok "dji4g UPSTREAM describes what the test actually proves" \
    || bad "dji4g UPSTREAM no longer matches what this test checks"

echo
if [ "$fail" = 0 ]; then echo "DJI4GHUB INTEGRATION OK"; else echo "DJI4GHUB INTEGRATION PROBLEM"; exit 1; fi
