#!/bin/bash
# Test the vendored dj4ghub integration on the Cardputer Zero image: the
# launcher entry, the pinned sources, and the build wiring that installs them.
#
# Deliberately static: nothing here imports or executes the vendored Python
# (the same rule tests/cz-recon.sh follows - freshly vendored code should not
# run on the build host silently). The front end's own behaviour is covered by
# dj4ghub's test suite; this test guards the image-side contract.
#
# dji4ghub.py is LOCALLY PATCHED (progress hints for the two long dji4g
# actions), so the pin below is the patched blob and one section asserts the
# patch itself - the same arrangement tests/cz-recon.sh uses for i18n.py.
# dji4g stays verbatim here and is patched at build time by 01-run.sh.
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
DJI4GHUB_COMMIT=ce58809016fa4b4860cd2c42a78d8a32935eb183
DJI4G_COMMIT=b90d5fac2f84ac031ffd14ed7c1f3206a5c0f63c
# dji4ghub.py is LOCALLY PATCHED, not upstream verbatim: the two long menu
# actions print a progress hint (see the patch section below and UPSTREAM).
# The 180 s / 240 s timeout policy itself is upstream 2.10.2. This pin is the
# PATCHED blob, so it still catches any later accidental edit or re-vendor.
# Upstream 2.10.2's blob is 68214bf2b4f1...2791; the 2.10.0 that this replaces
# used upstream blob f8937397c649...e4eda8 and patched blob b89ec9b8...cb5478.
check_sha "$APP_SRC"  dji4ghub.py d73ccc2d8290dba12b4299fe6425803770c08eeb608142fa4ab66ffc5a39061b
check_sha "$APP_SRC"  LICENSE     0dabdcd5266e4f19ff47489154ee93cbc07e2efc6db06cd8520cbb53d44e4d3f
check_sha "$BACK_SRC" dji4g       530cffe20af3b5df742a9741cb2ded5dbeffe2dfa8926e9910bdcfdcecea5240
check_sha "$BACK_SRC" LICENSE     d5cc4e65a7b0ab95080cf8b0f89b61459a57f765dfdbbad619de40fb7ec29a7c
grep -qF '__version__ = "2.10.2"' "$APP_SRC/dji4ghub.py" \
    && ok "the front end is the pinned 2.10.2" \
    || bad "dji4ghub.py is not 2.10.2 - UPSTREAM's commit and this file disagree"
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

echo "=== upstream timeout policy and local hints (LOCAL PATCH) ==="
# Upstream 2.10.2 owns the long-action ceilings. Keep both the upstream
# values/wiring and the local progress hints pinned: a re-vendor must not
# silently drop either.
grep -qF 'CONNECT_TIMEOUT = 180' "$APP_SRC/dji4ghub.py" \
    && ok "connect gets upstream's 180 s ceiling" \
    || bad "CONNECT_TIMEOUT is not 180: long connects would time out again"
grep -qF 'DIAGNOSTIC_TIMEOUT = 240' "$APP_SRC/dji4ghub.py" \
    && ok "the diagnostic gets upstream's 240 s ceiling" \
    || bad "DIAGNOSTIC_TIMEOUT is not 240"
grep -qF 'def run_dji4g(args: list[str], timeout: float = 20' "$APP_SRC/dji4ghub.py" \
    && ok "quick actions use upstream's 20 s default" \
    || bad "run_dji4g no longer defaults to 20 s"
n=$(grep -cF '"1": (CONNECT_ARGS, CONNECT_TIMEOUT)' "$APP_SRC/dji4ghub.py")
[ "$n" = 2 ] \
    && ok "both menu dispatchers pass CONNECT_TIMEOUT" \
    || bad "expected 2 CONNECT_TIMEOUT menu call sites, found $n"
n=$(grep -cF '(["debug", "connectivity"], DIAGNOSTIC_TIMEOUT)' "$APP_SRC/dji4ghub.py")
[ "$n" = 2 ] \
    && ok "both menu dispatchers pass DIAGNOSTIC_TIMEOUT" \
    || bad "expected 2 DIAGNOSTIC_TIMEOUT menu call sites, found $n"
# The Tkinter GUI is not shipped in this image (no python3-tk / dji4g-gui),
# but upstream 2.10.2 wires its Connect action to CONNECT_TIMEOUT; pin that
# so a later re-vendor cannot reintroduce the old 60 s GUI timeout.
grep -qF 'self._run_async(CONNECT_ARGS, CONNECT_TIMEOUT)' "$APP_SRC/dji4ghub.py" \
    && ok "GUI Connect uses CONNECT_TIMEOUT (not shipped, but consistent)" \
    || bad "GUI Connect lost CONNECT_TIMEOUT"

# The local patch is now only the hints. It is keyed on the ARGUMENT VECTOR,
# not the menu key, because the grouped text submenus funnel through
# _text_run_dji4g(args).
grep -qF 'LONG_ACTION_HINTS = (' "$APP_SRC/dji4ghub.py" \
    && ok "the local patch carries the hint mapping" \
    || bad "LONG_ACTION_HINTS is gone"
n=$(grep -cF 'hint = action_timeout_hint(args)' "$APP_SRC/dji4ghub.py")
[ "$n" = 2 ] \
    && ok "both the compact and the text runner print the hint" \
    || bad "expected 2 action_timeout_hint(args) call sites, found $n"
# Upstream's menu runners now pass their timeout explicitly; a re-vendored
# dji4ghub.py must not bring bare run_dji4g(args) calls back for menu actions.
# The character class stops this matching _text_run_dji4g(args).
bare=$(grep -cE '(^|[^_A-Za-z0-9])run_dji4g\(args\)$' "$APP_SRC/dji4ghub.py")
[ "$bare" = 0 ] \
    && ok "no menu action is left on the bare default" \
    || bad "$bare action(s) still call run_dji4g(args) with no timeout"
la=$(sed -n '/^LONG_ACTION_HINTS = (/,/^)/p' "$APP_SRC/dji4ghub.py")
case "$la" in
    *'(["connect"], "(up to a minute; Ctrl-C aborts)"'*'(["debug", "connectivity"], "(15 steps, several minutes; Ctrl-C aborts)"'*)
        ok "the hints are keyed on the dji4g argument vector" ;;
    *) bad "LONG_ACTION_HINTS no longer maps connect / debug connectivity" ;;
esac
nh=0
while IFS= read -r h; do
    nh=$((nh + 1))
    if [ "${#h}" -le 51 ]; then ok "hint fits the console (${#h} cols): $h"
    else bad "hint is ${#h} cols, too wide for the 53-column console: $h"; fi
done < <(printf '%s\n' "$la" | grep -oE '"\([^"]*\)"' | tr -d '"')
[ "$nh" = 2 ] && ok "both long actions say how long they may take" \
    || bad "expected 2 timeout hints, found $nh"
n=$(grep -c 'LOCAL PATCH (CardputerZero)' "$APP_SRC/dji4ghub.py")
[ "$n" -ge 3 ] && ok "the patch is marked in the file ($n LOCAL PATCH comments)" \
    || bad "expected >=3 LOCAL PATCH comments, found $n"
grep -qF 'LOCALLY PATCHED' "$APP_SRC/UPSTREAM" \
    && grep -qF 'd73ccc2d8290dba12b4299fe6425803770c08eeb608142fa4ab66ffc5a39061b' "$APP_SRC/UPSTREAM" \
    && grep -qF '68214bf2b4f16635529fc9e892201233b7ab8c88b03e90f5717ea74421752791' "$APP_SRC/UPSTREAM" \
    && grep -q 'Local patch to dji4ghub.py' "$APP_SRC/UPSTREAM" \
    && ok "UPSTREAM records both blobs and documents the patch" \
    || bad "UPSTREAM does not document dji4ghub.py as patched with both blob hashes"

echo "=== the compact screens still fit the 53x14 panel ==="
# 2.10.0 added the grouped submenus. Measured from the renderers (header 4 +
# ceil(items/2) + footer 3): main card 12 rows, SMS 9, Hotspot 9, System 10.
grep -qF 'CARD_INNER = 51' "$APP_SRC/dji4ghub.py" \
    && ok "the card is still 51 columns inside its borders (53 total)" \
    || bad "CARD_INNER moved: the card no longer fits the 53-column console"
grep -qF 'def render_compact_submenu(' "$APP_SRC/dji4ghub.py" \
    && ok "the grouped submenus render through the compact card renderer" \
    || bad "render_compact_submenu is gone: the 2.10.0 submenus changed shape"
grep -qF 'the Cardputer console is 53 columns' "$APP_SRC/dji4ghub.py" \
    && ok "upstream still documents the 53-column console" \
    || bad "upstream's 53-column note is gone - re-measure the panel fit"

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

echo "=== the /usr/sbin PATH fix (CZ_SBIN_PATH) ==="
# dji4g picks its DHCP client with a bare `command -v dhclient`, and dhclient is
# /usr/sbin/dhclient - which a login shell does not have on PATH. Run straight
# from SSH it exits 4 with "ERROR: DHCP client required" even though
# isc-dhcp-client is installed. Measured on the device 2026-12-24: rc=4 without
# the line, rc=0 "dji4g v2.0.0" with it, under the same login PATH.
grep -qF 'SBIN_MARKER = "# CZ_SBIN_PATH"' "$INSTALL" \
    && ok "01-run.sh inserts a marked PATH line into the installed dji4g" \
    || bad "the CZ_SBIN_PATH insertion is gone: dji4g from a login shell exits 4"
grep -qF 'PATH="/usr/local/sbin:/usr/sbin:/sbin${PATH:+:$PATH}"' "$INSTALL" \
    && ok "it prepends the sbin dirs, keeping the caller's PATH" \
    || bad "the inserted line no longer prepends, or lost \${PATH:+:\$PATH}"
grep -qF '${PATH:+:$PATH}' "$INSTALL" \
    && ok "an empty PATH cannot leave a trailing colon (which would mean cwd)" \
    || bad "the empty-PATH guard is gone"
grep -qF 'if SBIN_MARKER not in patched:' "$INSTALL" \
    && ok "the insertion is idempotent" \
    || bad "the insertion is unguarded - a re-run would stack PATH lines"
grep -qF 'lines[0].startswith("#!")' "$INSTALL" \
    && ok "it refuses to insert if the shebang is missing" \
    || bad "no shebang guard: the PATH line could land above the shebang"
PL=$(grep -n 'patched = mod.patch_dji4g_source(source)' "$INSTALL" | head -1 | cut -d: -f1)
SL=$(grep -n 'if SBIN_MARKER not in patched:' "$INSTALL" | head -1 | cut -d: -f1)
if [ -n "$PL" ] && [ -n "$SL" ] && [ "$PL" -lt "$SL" ]; then
    ok "inserted after dj4ghub's patch (line $PL < $SL), so its regexes are undisturbed"
else
    bad "ordering wrong (patch at ${PL:-none}, insert at ${SL:-none})"
fi
grep -qF 'CZ_SBIN_PATH' "$BACK_SRC/UPSTREAM" \
    && ok "dji4g UPSTREAM documents the addition" \
    || bad "dji4g UPSTREAM does not mention CZ_SBIN_PATH"
# Simulate the insertion and parse the result. `bash -n` only parses; it does
# not execute the vendored script, so the no-execution rule still holds.
tmp=$(mktemp)
{ head -1 "$BACK_SRC/dji4g"
  printf '%s\n' 'PATH="/usr/local/sbin:/usr/sbin:/sbin${PATH:+:$PATH}"  # CZ_SBIN_PATH'
  tail -n +2 "$BACK_SRC/dji4g"; } > "$tmp"
if bash -n "$tmp" 2>/dev/null; then ok "the inserted line leaves dji4g parseable"
else bad "the insertion produces a script bash cannot parse"; fi
[ "$(head -1 "$tmp")" = '#!/usr/bin/env bash' ] \
    && [ "$(sed -n 2p "$tmp" | grep -c 'CZ_SBIN_PATH')" = 1 ] \
    && ok "the line lands on line 2, directly under the shebang" \
    || bad "the simulated insertion is not directly under the shebang"
rm -f "$tmp"
# The vendored blob itself must stay untouched - the fix belongs to the build.
grep -qF 'CZ_SBIN_PATH' "$BACK_SRC/dji4g" \
    && bad "the vendored blob was edited; the fix belongs in 01-run.sh only" \
    || ok "the vendored dji4g blob is still pristine (the pin above proves it)"

echo
if [ "$fail" = 0 ]; then echo "DJI4GHUB INTEGRATION OK"; else echo "DJI4GHUB INTEGRATION PROBLEM"; exit 1; fi
