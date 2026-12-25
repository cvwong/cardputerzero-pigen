#!/bin/bash
# Test the vendored dj4ghub integration on the Cardputer Zero image: the
# launcher entry, the pinned sources, and the build wiring that installs them.
#
# Deliberately static: nothing here imports or executes the vendored Python
# (the same rule tests/cz-recon.sh follows - freshly vendored code should not
# run on the build host silently). The front end's own behaviour is covered by
# dj4ghub's test suite; this test guards the image-side contract.
#
# Both vendored files are upstream VERBATIM. dji4ghub.py carried a LOCAL PATCH
# for the two long dji4g actions through 2.8.0 and 2.10.0; both halves were
# fixed upstream - the timeouts in ce58809 (2.10.2) and the "this may take a
# while" hints in 591f773 (2.10.3) - and the patch retired. One section below
# asserts the timeouts and the hints are still there as upstream's own constants,
# and that no local divergence has crept back in. dji4g is verbatim here too and
# is patched at build time by 01-run.sh. Another section pins that the NOPASSWD
# rule upstream's installer can write stays unreachable: this image is CLI-only
# by target, ships no GUI and no sudoers drop-in, and never runs the installer.
# One more section pins what the panel's diagnostic really runs - every dji4g
# call is prefixed with sudo and there is no per-action allowlist - plus the
# backend facts that decide what its output can prove: the _need_connect gate,
# disconnect unbinding option as well as cdc_ether, and net_dhcp_acquire's
# fallback to an address the interface already holds. docs/dji4g-diagnostics.md
# carries the hardware measurements behind all of it.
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
DJI4GHUB_COMMIT=9e225ab4f83fb110c0773884e70232d31464eefb
DJI4G_COMMIT=b90d5fac2f84ac031ffd14ed7c1f3206a5c0f63c
# Both pins are upstream VERBATIM blobs. dji4ghub.py's earlier locally patched
# blobs were b89ec9b870f10336753597fcf9439abbd524d444ab216414de4a5b4351cb5478
# (2.10.0, shipped in images ed84bbf and 8856a41), d73ccc2d...9061b (2.10.2 with
# the hint patch) and b4f42fa620188bd8...bff3af6f (2.8.0, shipped in image
# 9835336); both patches are upstream now.
check_sha "$APP_SRC"  dji4ghub.py 71497da2654f09f4e42d858788820835f208f774a29fa43b2e8f606306ea80c8
check_sha "$APP_SRC"  LICENSE     0dabdcd5266e4f19ff47489154ee93cbc07e2efc6db06cd8520cbb53d44e4d3f
check_sha "$BACK_SRC" dji4g       530cffe20af3b5df742a9741cb2ded5dbeffe2dfa8926e9910bdcfdcecea5240
check_sha "$BACK_SRC" LICENSE     d5cc4e65a7b0ab95080cf8b0f89b61459a57f765dfdbbad619de40fb7ec29a7c
grep -qF '__version__ = "2.11.0"' "$APP_SRC/dji4ghub.py" \
    && ok "the front end is the pinned 2.11.0" \
    || bad "dji4ghub.py is not 2.11.0 - UPSTREAM's commit and this file disagree"
# Anchored on the header line, not the bare hash: UPSTREAM's pin-history section
# also names the current commit, so an unanchored grep kept passing with the
# header reverted to the previous pin (mutation-tested).
grep -qE "^Commit    ${DJI4GHUB_COMMIT}\$" "$APP_SRC/UPSTREAM" \
    && ok "dj4ghub UPSTREAM's header names the pinned commit" \
    || bad "dj4ghub UPSTREAM's header does not name $DJI4GHUB_COMMIT"
grep -qE "^Commit    ${DJI4G_COMMIT}\$" "$BACK_SRC/UPSTREAM" \
    && ok "dji4g UPSTREAM's header names the pinned commit" \
    || bad "dji4g UPSTREAM's header does not name $DJI4G_COMMIT"
# Derived from the blob, so a stale Version line cannot sit next to a fresh
# file. The literal check above still pins which version we mean to ship.
v=$(sed -n 's/^__version__ = "\([^"]*\)"$/\1/p' "$APP_SRC/dji4ghub.py" | head -1)
[ -n "$v" ] && grep -qE "^Version   ${v}\$" "$APP_SRC/UPSTREAM" \
    && ok "dj4ghub UPSTREAM's version matches the vendored file ($v)" \
    || bad "dj4ghub UPSTREAM's version is not ${v:-unreadable} - header and blob disagree"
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

echo "=== the long-action timeouts are upstream now (patch retired) ==="
# 2.8.0 and 2.10.0 ran every menu action through run_dji4g's 60 s default, which
# is below what `connect` (~85 s worst case: dhclient lease, ping, curl probe)
# and `debug connectivity` (~100 s, a 15-step sweep) take. We carried a LOCAL
# PATCH for it; upstream ce58809 put the same fix in, so the vendored file is
# verbatim again. These keep the values honest across a re-vendor and prove no
# local divergence crept back in.
grep -qF 'CONNECT_TIMEOUT = 180' "$APP_SRC/dji4ghub.py" \
    && grep -qF 'DIAGNOSTIC_TIMEOUT = 240' "$APP_SRC/dji4ghub.py" \
    && ok "connect gets 180 s and the diagnostic 240 s (~2x the measured worst case)" \
    || bad "the long-action timeouts are not 180 / 240"
grep -qF 'def run_dji4g(args: list[str], timeout: float = 20' "$APP_SRC/dji4ghub.py" \
    && ok "every other action keeps upstream's 20 s default" \
    || bad "run_dji4g's default is not 20 s - re-read what upstream ships"
# Named per site, then cross-checked against the total: 2 menu connect +
# 2 menu diagnostic + 1 GUI = 5. A re-vendor that dropped any one would leave
# that path on the 20 s default.
n=$(grep -cF '"1": (CONNECT_ARGS, CONNECT_TIMEOUT)' "$APP_SRC/dji4ghub.py")
[ "$n" = 2 ] \
    && ok "both menu dispatchers pass CONNECT_TIMEOUT" \
    || bad "expected 2 CONNECT_TIMEOUT menu call sites, found $n"
n=$(grep -cF '(["debug", "connectivity"], DIAGNOSTIC_TIMEOUT)' "$APP_SRC/dji4ghub.py")
[ "$n" = 2 ] \
    && ok "both menu dispatchers pass DIAGNOSTIC_TIMEOUT" \
    || bad "expected 2 DIAGNOSTIC_TIMEOUT menu call sites, found $n"
# The Tkinter GUI is not shipped in this image (no python3-tk, no dji4g-gui
# wrapper), but upstream wires its Connect action to CONNECT_TIMEOUT; pin that
# so a later re-vendor cannot reintroduce a shorter GUI timeout.
grep -qF 'self._run_async(CONNECT_ARGS, CONNECT_TIMEOUT)' "$APP_SRC/dji4ghub.py" \
    && ok "GUI Connect uses CONNECT_TIMEOUT (not shipped, but consistent)" \
    || bad "GUI Connect lost CONNECT_TIMEOUT"
total=$(grep -cE 'CONNECT_TIMEOUT\)|DIAGNOSTIC_TIMEOUT\)' "$APP_SRC/dji4ghub.py")
[ "$total" = 5 ] \
    && ok "the three site counts add up to all 5 uses of the constants" \
    || bad "expected 5 uses of the timeout constants in total, found $total"
# No menu action may be left on a bare default. The character class stops this
# matching _text_run_dji4g(args), which forwards an explicit timeout.
bare=$(grep -cE '(^|[^_A-Za-z0-9])run_dji4g\(args\)$' "$APP_SRC/dji4ghub.py")
[ "$bare" = 0 ] \
    && ok "no menu action is left on a bare default timeout" \
    || bad "$bare action(s) still call run_dji4g(args) with no timeout"
# The patch is retired, so the file must carry no trace of it.
n=$(grep -c 'LOCAL PATCH' "$APP_SRC/dji4ghub.py")
[ "$n" = 0 ] && ok "no LOCAL PATCH markers: dji4ghub.py is upstream verbatim" \
    || bad "$n LOCAL PATCH marker(s) remain - the file has diverged from upstream"
for gone in 'def action_timeout' 'LONG_ACTIONS' 'DEFAULT_ACTION_TIMEOUT'; do
    grep -qF "$gone" "$APP_SRC/dji4ghub.py" \
        && bad "our retired helper '$gone' is back in the vendored file" \
        || ok "our retired helper '$gone' is absent"
done
# Anchored on the exact claim, not the bare word: "verbatim" also appears in the
# pin table and the history section, so a plain grep survived deleting the
# sentence (mutation-tested).
grep -qE '^  dji4ghub\.py  71497da2[0-9a-f]{56}  verbatim$' "$APP_SRC/UPSTREAM" \
    && grep -qF 'Both files are upstream verbatim' "$APP_SRC/UPSTREAM" \
    && grep -qF 'b89ec9b870f10336753597fcf9439abbd524d444ab216414de4a5b4351cb5478' "$APP_SRC/UPSTREAM" \
    && grep -q 'Why the local patch existed' "$APP_SRC/UPSTREAM" \
    && ok "UPSTREAM pins the verbatim blob and records the retired patch" \
    || bad "UPSTREAM does not record both the verbatim pin and the patch history"

echo "=== the long actions announce themselves on the panel ==="
# Neither menu can show progress while the child runs, so a silent 180 s connect
# reads as a freeze on a 53-column console and invites pulling power. These
# lines came from our retired LOCAL PATCH and are upstream as of 2.10.3.
grep -qF 'CONNECT_HINT = "(up to a minute; Ctrl-C aborts)"' "$APP_SRC/dji4ghub.py" \
    && grep -qF 'DIAGNOSTIC_HINT = "(15 steps, several minutes; Ctrl-C aborts)"' \
       "$APP_SRC/dji4ghub.py" \
    && ok "both long actions have an upstream hint" \
    || bad "the hint constants changed - re-measure them against the console"
grep -qF 'def action_hint(' "$APP_SRC/dji4ghub.py" \
    && ok "action_hint() keys the hint off the argument vector" \
    || bad "action_hint is gone: a re-vendor dropped the hints"
n=$(grep -cF 'hint = action_hint(args)' "$APP_SRC/dji4ghub.py")
[ "$n" = 2 ] \
    && ok "both the compact and the text menu print the hint" \
    || bad "expected 2 hint print sites, found $n"
# Measured from the file, not from literals copied into this test: a hardcoded
# list would keep passing however wide upstream made the hints.
nh=0
while IFS= read -r h; do
    nh=$((nh + 1))
    [ "${#h}" -le 51 ] && ok "hint fits the console (${#h} cols): $h" \
        || bad "hint is ${#h} cols, too wide for the 53-column console: $h"
done < <(grep -oE '^(CONNECT_HINT|DIAGNOSTIC_HINT) = "\([^"]*\)"' "$APP_SRC/dji4ghub.py" \
         | sed 's/.* = "//; s/"$//')
[ "$nh" = 2 ] && ok "both hints were measured from the vendored file" \
    || bad "expected 2 hint constants in the file, found $nh"

echo "=== the 2.11.0 SMS inbox features are present ==="
# The exact blob is pinned above, but keep the two user-visible additions
# explicit so a future re-vendor note cannot quietly drop them from the image.
grep -qF 'SMS_INBOX_PAGE_SIZE = 8' "$APP_SRC/dji4ghub.py" \
    && ok "the text/compact inbox pages 8 messages at a time" \
    || bad "SMS_INBOX_PAGE_SIZE is not 8"
grep -qF 'def sms_delete(' "$APP_SRC/dji4ghub.py" \
    && grep -qF 'def sms_delete_cli(' "$APP_SRC/dji4ghub.py" \
    && ok "SMS delete exists for the inbox and the CLI" \
    || bad "the SMS delete helpers are missing"
grep -qF 'sms_cmd.add_argument("action", choices=("list", "read", "delete"))' "$APP_SRC/dji4ghub.py" \
    && ok "the sms CLI exposes the delete action" \
    || bad "the sms CLI has no delete action"
grep -qF 'text="Delete"' "$APP_SRC/dji4ghub.py" \
    && ok "the GUI inbox has a Delete button" \
    || bad "the GUI Delete button is gone"
grep -qF 'command=body.yview' "$APP_SRC/dji4ghub.py" \
    && ok "the GUI message body has its own scrollbar" \
    || bad "the GUI message-body scrollbar is gone"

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

echo "=== no passwordless sudo rule reaches this image ==="
# Upstream's installer writes /etc/sudoers.d/dji4g-hub granting NOPASSWD on
# dji4g and the hotspot buttons - but only for a GUI install, and this image is
# CLI-only by target. The grant is therefore unreachable here, which is the
# state we want: the panel menus escalate through an interactive sudo and prompt
# on the console. Pin the gating so a re-vendor cannot make the step
# unconditional or flip the default, and pin our build so it never runs the
# installer nor ships a drop-in of its own.
grep -qF 'with_gui = args.target != "cardputer-zero"' "$APP_SRC/dji4ghub.py" \
    && ok "install --target cardputer-zero defaults to CLI-only" \
    || bad "the CLI-only default for our target is gone: install would deploy the GUI"
grep -qF 'install.add_argument("--gui", dest="with_gui", action="store_true", default=None,' \
     "$APP_SRC/dji4ghub.py" \
    && ok "--gui stays opt-in (default=None, so the target decides)" \
    || bad "--gui's default changed: the sudoers step could run unasked"
# The guard has to precede anything that touches the filesystem, or the early
# return is decoration. Ordered by line numbers measured from the extracted
# body, not from literals copied in here.
sbody=$(awk '/^    def step_sudoers\(/{f=1;next} f&&/^    def /{exit} f' "$APP_SRC/dji4ghub.py")
if [ -n "$sbody" ]; then
    printf '%s\n' "$sbody" | grep -qF 'CLI-only install: no passwordless sudo rule needed.' \
        && ok "step_sudoers says why it skips the rule" \
        || bad "step_sudoers lost its CLI-only explanation"
    g=$(printf '%s\n' "$sbody" | grep -n 'if not self.with_gui:' | head -1 | cut -d: -f1)
    m=$(printf '%s\n' "$sbody" | grep -n 'SUDOERS_DIR.mkdir' | head -1 | cut -d: -f1)
    w=$(printf '%s\n' "$sbody" | grep -n 'render_sudoers(user)' | head -1 | cut -d: -f1)
    if [ -n "$g" ] && [ -n "$m" ] && [ -n "$w" ] && [ "$g" -lt "$m" ] && [ "$g" -lt "$w" ]; then
        ok "the CLI-only guard runs before anything is written (line $g < $m/$w)"
    else
        bad "the sudoers guard no longer precedes the write (guard ${g:-none}, mkdir ${m:-none}, write ${w:-none})"
    fi
else
    bad "step_sudoers not found - upstream renamed it; re-read the installer"
fi
# One definition plus exactly one caller, and the ordering check above proves
# that caller is the gated step. A second caller would be a new path to the rule.
n=$(grep -c 'render_sudoers(' "$APP_SRC/dji4ghub.py")
[ "$n" = 2 ] \
    && ok "render_sudoers has one definition and one caller" \
    || bad "expected def + 1 call of render_sudoers, found $n occurrences"
# The GUI is the only consumer of the rule, and it cannot run here: python3-tk
# is not installed and no GUI wrapper ships. So even an explicit --gui would
# produce a broken desktop entry rather than a working privileged path.
grep -qx 'python3-tk' "$PKGS" \
    && bad "python3-tk is declared: the GUI could run, and with it the NOPASSWD path" \
    || ok "python3-tk is absent, so the GUI that needs the rule cannot run"
grep -q 'dji4g-gui' "$INSTALL" \
    && bad "01-run.sh installs a GUI wrapper" \
    || ok "no GUI wrapper is installed"
# Our own build side: the files are install -D'd, the installer never runs, and
# no stage drops anything into /etc/sudoers.d.
# Comment lines are stripped first: 01-run.sh explains that a *later on-device*
# `dji4ghub install` recognises the deployed copy, and that prose is not an
# invocation. Only a real one would run the installer's steps at build time.
n=$(grep -vE '^[[:space:]]*#' "$INSTALL" | grep -cE 'dji4ghub(\.py)?[[:space:]]+install')
[ "$n" = 0 ] \
    && ok "the build never runs dji4ghub install (only its comment mentions it)" \
    || bad "$n non-comment line(s) in 01-run.sh run dji4ghub install"
n=$(grep -rl 'sudoers' "$HERE"/../stage*/*/*-run.sh "$HERE"/../export-image/*/*-run.sh 2>/dev/null | wc -l)
[ "$n" = 0 ] \
    && ok "no stage run script mentions sudoers" \
    || bad "$n stage run script(s) mention sudoers"
n=$(find "$FILES" -iname '*sudoers*' 2>/dev/null | wc -l)
[ "$n" = 0 ] \
    && ok "no sudoers drop-in is vendored under files/" \
    || bad "$n sudoers file(s) sit under files/ waiting to be installed"
# Without the rule the menus prompt for the password, because dji4g_prefix
# returns a bare ["sudo"] unless the caller passes noninteractive. Four of the
# five such callers are inside the unshipped Tkinter section; the fifth is
# _usb_mode_state's read-only AT+QCFG probe, reached only from the text menu
# (never from the compact menu key d runs), and it returns None on failure so
# the menu stays quiet instead of printing a misleading ECM hint.
gui=$(grep -n '^# Tkinter GUI' "$APP_SRC/dji4ghub.py" | head -1 | cut -d: -f1)
tot=$(grep -c 'noninteractive=True' "$APP_SRC/dji4ghub.py")
pre=$(awk -v g="$gui" 'NR<g && /noninteractive=True/{n++} END{print n+0}' "$APP_SRC/dji4ghub.py")
if [ -n "$gui" ] && [ "$tot" = 5 ] && [ "$pre" = 1 ]; then
    ok "4 of the 5 sudo -n sites are inside the unshipped GUI, the other is _usb_mode_state"
else
    bad "sudo -n sites moved (total ${tot:-0}, before the GUI section ${pre:-0}, marker ${gui:-none})"
fi
ubody=$(awk '/^def _usb_mode_state\(/{f=1;next} f&&/^def /{exit} f' "$APP_SRC/dji4ghub.py")
n=$(printf '%s\n' "$ubody" | grep -A1 'if not result.ok:' | grep -c 'return None')
[ "$n" = 1 ] \
    && ok "the one menu-side sudo -n probe degrades to None instead of erroring" \
    || bad "_usb_mode_state no longer returns None when sudo -n is refused"
ml=$(grep -n '^def menu_loop(' "$APP_SRC/dji4ghub.py" | head -1 | cut -d: -f1)
cl=$(grep -n 'if _usb_mode_state() is False:' "$APP_SRC/dji4ghub.py" | head -1 | cut -d: -f1)
nx=$(awk -v s="${ml:-0}" 'NR>s && /^def /{print NR; exit}' "$APP_SRC/dji4ghub.py")
if [ -n "$ml" ] && [ -n "$cl" ] && [ -n "$nx" ] && [ "$cl" -gt "$ml" ] && [ "$cl" -lt "$nx" ]; then
    ok "that probe is called only from the text menu, not the compact card key d runs"
else
    bad "_usb_mode_state's caller moved (menu_loop ${ml:-none}, call ${cl:-none}, next def ${nx:-none})"
fi

echo "=== the panel escalates every dji4g call, and what its output proves ==="
# Measured on hardware 2026-12-26; see docs/dji4g-diagnostics.md. Panel key 7 is
# `sudo dji4g debug connectivity`, not a bare call, so an unprivileged run over
# SSH is a DIFFERENT path and its output proves less than it looks. Pin the
# escalation, the gate that stops a disconnected dongle from burning the 240 s
# budget, and the two fallbacks that make an unprivileged OK ambiguous.
pbody=$(awk '/^def dji4g_prefix\(/{f=1;next} f&&/^def /{exit} f' "$APP_SRC/dji4ghub.py")
if [ -n "$pbody" ]; then
    grep -qF 'def dji4g_prefix(noninteractive: bool = False) -> list[str]:' \
         "$APP_SRC/dji4ghub.py" \
        && ok "dji4g_prefix is never told which action runs, so it cannot allowlist one" \
        || bad "dji4g_prefix's signature changed - re-read whether escalation is still uniform"
    printf '%s\n' "$pbody" \
        | grep -qF 'return ["sudo", "-n"] if noninteractive else ["sudo"]' \
        && ok "an interactive caller always gets a bare sudo prefix" \
        || bad "the interactive sudo prefix changed - the panel may stop escalating"
    r=$(printf '%s\n' "$pbody" | grep -n 'if is_root():' | head -1 | cut -d: -f1)
    s=$(printf '%s\n' "$pbody" | grep -n 'return \["sudo"' | head -1 | cut -d: -f1)
    if [ -n "$r" ] && [ -n "$s" ] && [ "$r" -lt "$s" ]; then
        ok "being root is the only escape, checked before the sudo return ($r < $s)"
    else
        bad "the is_root escape moved (is_root ${r:-none}, sudo return ${s:-none})"
    fi
else
    bad "dji4g_prefix not found - upstream renamed it; re-read the dispatch"
fi
grep -qF 'return run(dji4g_prefix(noninteractive) + ["dji4g"] + args, timeout=timeout)' \
     "$APP_SRC/dji4ghub.py" \
    && ok "run_dji4g routes every call through that prefix" \
    || bad "run_dji4g no longer composes dji4g_prefix - some calls could skip sudo"
n=$(grep -cE 'PRIVILEGED|NEEDS_SUDO|SUDO_ACTIONS' "$APP_SRC/dji4ghub.py")
[ "$n" = 0 ] \
    && ok "no per-action escalation allowlist exists to drift out of date" \
    || bad "$n allowlist-style identifier(s) appeared: escalation may now be selective"
# Four sites hardcode "sudo" into what they print before running: the compact
# menu, the text menu, the CLI's sms send, and the unshipped GUI log. That text
# is truthful only while the prefix above is unconditional; if escalation ever
# became selective, all four would lie on screen.
n=$(grep -cF -- '--- Executing: sudo dji4g ' "$APP_SRC/dji4ghub.py")
[ "$n" = 4 ] \
    && ok "all 4 'Executing: sudo dji4g' banners match the unconditional prefix" \
    || bad "expected 4 sudo banners (2 menus, sms send, GUI), found $n"
# Backend: a dongle whose AT port is gone exits before the 15 steps start, so it
# cannot consume the 240 s budget - and a plain `disconnect` removes that port,
# because it unbinds option as well as cdc_ether. Observed on hardware: all four
# ttyUSB nodes disappear, so "disconnect, then diagnose" measures nothing.
grep -qF 'connectivity) _need_connect || exit 0; debug_connectivity ;;' "$BACK_SRC/dji4g" \
    && ok "debug connectivity is gated on _need_connect and exits before the 15 steps" \
    || bad "the connectivity gate changed - a missing AT port could reach the slow steps"
nbody=$(awk '/^_need_connect\(\) \{/{f=1;next} f&&/^\}/{exit} f' "$BACK_SRC/dji4g")
if printf '%s\n' "$nbody" | grep -qF 'find_at_port' \
   && printf '%s\n' "$nbody" | grep -qF 'Not connected. Drivers not loaded.'; then
    ok "_need_connect wants an AT port and says so when there is none"
else
    bad "_need_connect no longer checks find_at_port, or lost its message"
fi
dbody=$(awk '/^cmd_disconnect\(\) \{/{f=1;next} f&&/^\}/{exit} f' "$BACK_SRC/dji4g")
if printf '%s\n' "$dbody" | grep -qF 'driver_unbind "option"' \
   && printf '%s\n' "$dbody" | grep -qF 'driver_unbind "cdc_ether"'; then
    ok "disconnect unbinds option as well as cdc_ether, taking the AT port with it"
else
    bad "cmd_disconnect's unbind list changed - re-check whether the AT port survives"
fi
# An unprivileged run still prints "DHCP OK": net_dhcp_acquire's dhclient cannot
# run without root, and the function then reads whatever address the interface
# already has. That OK is not evidence DHCP acquisition works; only root proves it.
hbody=$(awk '/^net_dhcp_acquire\(\) \{/{f=1;next} f&&/^\}/{exit} f' "$BACK_SRC/dji4g")
if printf '%s\n' "$hbody" | grep -qF 'dhclient' \
   && printf '%s\n' "$hbody" | grep -qF 'ip -4 addr show "$iface"'; then
    ok "net_dhcp_acquire falls back to the existing address when dhclient cannot run"
else
    bad "net_dhcp_acquire's fallback changed - re-read what its OK line proves"
fi
# Nothing in either file deactivates a PDP context, so the tool's only teardown is
# the driver unbind above. (On hardware the LTE default bearer refuses
# AT+CGACT=0,<cid> with a bare ERROR anyway - see the doc.)
n=$(grep -c 'CGACT=0' "$BACK_SRC/dji4g")
m=$(grep -c 'CGACT=0' "$APP_SRC/dji4ghub.py")
[ "$n" = 0 ] && [ "$m" = 0 ] \
    && ok "neither file deactivates a PDP context (only AT+CGACT=1,1 and AT+CGACT?)" \
    || bad "CGACT=0 appeared (backend $n, front end $m): teardown is no longer unbind-only"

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
