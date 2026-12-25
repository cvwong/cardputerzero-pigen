#!/bin/bash
# E2E test for the Network -> Net Recon entry (CV-Recon on the panel console).
#
# This replaces the wavemon-on-tty2 monitor, which was removed because binding a
# curses app to a terminal the menu does not own put all its behaviour in
# VT/getty plumbing: it deadlocked its own shutdown, and after that was fixed it
# still exited after ~1s in some runs and stayed up in others. So the property
# that matters most here is that NO such plumbing exists - cz-recon is an
# ordinary console child of the menu, on the terminal the menu already owns.
#
# The assertions therefore guard three things: the vendored source is the pinned
# upstream unmodified, only the curses front end is reachable (never the
# framebuffer/evdev one), and no privileged nmap copy is installed.
#
# Deliberately static: nothing here imports or executes the vendored Python.
# Running freshly fetched third-party code on the build host is not something a
# test should do silently. The wrapper's own behaviour is exercised with mocks.
# Run: bash tests/cz-recon.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
FEAT="$HERE/../stage2/06-cpz-features"
SRC="$FEAT/files/cz-recon-src"
WRAPPER="$FEAT/files/cz-recon"
PKGS="$FEAT/00-packages"
INSTALL="$FEAT/01-run.sh"
THEMED="$FEAT/files/cz-menu-theme"
PLAIN="$FEAT/files/cz-menu"

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
MOCK="$WORK/bin"; mkdir -p "$MOCK"
export CZ_TEST_CALLS="$WORK/calls.log"

# The wrapper defaults to the absolute /usr/bin/python3, so a PATH mock cannot
# intercept it - CZ_RECON_PYTHON is the seam that can. Record the environment it
# was handed, not just the argv: pinning CYBERRECON_UI is the whole point.
cat > "$MOCK/python3" <<'EOF'
#!/bin/bash
printf 'PYTHON ui=%s argv=%s\n' "${CYBERRECON_UI:-unset}" "$*" >> "$CZ_TEST_CALLS"
exit "${CZ_TEST_PY_RC:-0}"
EOF
cat > "$MOCK/nmap" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK"/*

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
calls() { cat "$CZ_TEST_CALLS" 2>/dev/null; }
called() { calls | grep -q "$1"; }
# run_wrapper <libdir>
# The wrapper's PATH is REPLACED with the mock dir, not prepended: the "nmap is
# missing" case has to hold even when the build host has nmap installed. Only the
# wrapper runs that way - the harness itself still needs the real PATH for
# sha256sum/grep/awk. /bin/bash is absolute so env cannot resolve it against the
# restricted PATH it is about to install.
run_wrapper() {
    local lib="$1"
    : > "$CZ_TEST_CALLS"
    env PATH="$MOCK" CZ_RECON_LIB="$lib" CZ_RECON_PYTHON="$MOCK/python3" \
        /bin/bash "$WRAPPER" 2>&1
}

echo "=== the vendored source is the pinned upstream, unmodified ==="
# sha256 pins, taken from upstream commit 6858f5d. These catch both a truncated
# download and a later "harmless" local tweak to vendored code, which would make
# the tree diverge from the commit UPSTREAM claims it came from.
PIN_COMMIT=6858f5d18216aeb4318646db8019e089ac5ec746
check_sha() {
    local f="$1" want="$2" got
    got=$(sha256sum "$SRC/$f" 2>/dev/null | cut -d' ' -f1)
    [ "$got" = "$want" ] && ok "$f matches the pinned upstream blob" \
        || bad "$f does not match the pin (got ${got:-missing})"
}
check_sha tui.py   e55a31e06717d3dd3d3755349aa360e8f2e5e75673308c387054e35996ac2036
check_sha recon.py 1421aef206f5eec783c3727779105b46eeae045ef5759b261210a80d111095fa
# i18n.py is LOCALLY PATCHED, not upstream verbatim: limited.2/.8/.9 were rewritten
# for this image (see the patch section below and UPSTREAM). This pin is the
# patched blob, so it still catches any later accidental edit or re-vendor.
check_sha i18n.py  f3d5370bb5a643aa67782ca99e976b511a4b795d892588ef0c646e28f74d0326
check_sha LICENSE  ec48038b855cb32321e1cab2041fb7984717d860640170aedbc96b28e7bafb1b
grep -qF "$PIN_COMMIT" "$SRC/UPSTREAM" \
    && ok "UPSTREAM records the pinned commit" || bad "UPSTREAM does not name $PIN_COMMIT"
# MIT requires the notice to travel with the code.
grep -q 'MIT License' "$SRC/LICENSE" && ok "LICENSE is the MIT text" || bad "LICENSE is not MIT"
grep -q 'nicsanchezr' "$SRC/LICENSE" \
    && ok "the upstream copyright holder is credited" || bad "copyright attribution missing"

echo "=== the limited-mode notice is accurate for THIS image ==="
# Upstream's notice blames an app sandbox and tells the user to turn off
# "Isolation" in a Gh0st OS settings menu that does not exist here. On this image
# limited mode means nmap's file capabilities are absent, usually because an
# nmap upgrade dropped them, and the fix is to re-grant them.
# Strip comments first: the LOCAL PATCH comment names Gh0st OS to explain what
# was removed, so a whole-file grep matched the rationale, not the notice.
grep -vE '^[[:space:]]*#' "$SRC/i18n.py" | grep -q 'Gh0st' \
    && bad "the notice still points at a Gh0st OS menu that does not exist here" \
    || ok "no Gh0st OS instructions in the notice"
# net.isolation is a different, legitimate string about AP client isolation, so
# check the notice keys specifically rather than the word "isolation" anywhere.
# -A1 is required: each tuple holds Spanish on the key line and English on the
# next, so matching only the key line would miss an English-only regression.
grep -A1 -E '\("limited\.[89]",' "$SRC/i18n.py" | grep -q '[Ii]solation' \
    && bad "the notice still tells the user to turn off Isolation" \
    || ok "the notice no longer mentions turning off Isolation"
grep -vE '^[[:space:]]*#' "$SRC/i18n.py" | grep -q 'This system sandboxes apps' \
    && bad "the notice still blames a sandbox that is not the reason here" \
    || ok "the notice no longer blames a sandbox"
# The actionable fix must be present and complete in BOTH languages (the table
# holds Spanish then English for each key).
n=$(grep -c 'setcap cap_net_raw,cap_net_admin,cap_net_bind_service+eip /usr/bin/nmap' "$SRC/i18n.py")
[ "$n" -eq 2 ] && ok "the full setcap command appears in both languages" \
    || bad "expected the command in 2 languages, found $n"
grep -q 'LOCAL PATCH (CardputerZero)' "$SRC/i18n.py" \
    && ok "the patch is marked in the source" || bad "the local patch is not marked - it looks like upstream"
grep -q 'LOCALLY PATCHED\|locally patched\|LOCAL PATCH' "$SRC/UPSTREAM" \
    && ok "UPSTREAM records that i18n.py is patched" || bad "UPSTREAM still claims i18n.py is verbatim"

echo "=== only the curses front end is shipped ==="
# gfx.py is the framebuffer/evdev front end. It must not be vendored at all: it
# opens the keyboard without EVIOCGRAB (racing the menu's own key reads) and
# paints over fbcon's surface, and it needs python3-pil.
[ ! -e "$SRC/gfx.py" ] && ok "gfx.py is not vendored" || bad "gfx.py is present - the display-stealing front end came back"
for f in tui.py recon.py i18n.py; do
    grep -qE '^\s*(from PIL|import PIL)' "$SRC/$f" \
        && bad "$f imports Pillow at module level - curses mode must not need it" \
        || ok "$f needs no Pillow"
done
# tui.py may still reference gfx, but only lazily inside run_gfx(). A module-level
# import would make the curses path fail on an image with no Pillow.
awk '/^import gfx|^from gfx/{bad=1} END{exit !bad}' "$SRC/tui.py" \
    && bad "tui.py imports gfx at module level" \
    || ok "tui.py's gfx import stays lazy, inside run_gfx()"
grep -q 'import gfx' "$SRC/tui.py" \
    && ok "the lazy gfx import is still there (upstream unmodified)" \
    || bad "tui.py no longer references gfx - the pin or the file changed"

echo "=== the wrapper pins curses and preflights before taking the terminal ==="
out=$(run_wrapper "$SRC"); rc=$?
# Both menus do `[ "$rc" -eq 100 ] || pause`, so a clean quit must exit 100 to
# skip the "press any key" screen and drop straight back to the menu.
[ "$rc" = 100 ] && ok "exits 100 on a clean quit, so the menu skips its pause" \
    || bad "exit was $rc, expected 100 (the menu would show press-any-key): $out"
# A real failure must NOT be swallowed into 100, or its message would vanish
# before the user could read it.
export CZ_TEST_PY_RC=3
out=$(run_wrapper "$SRC"); rc=$?
[ "$rc" = 3 ] && ok "passes a non-zero UI status through unchanged" \
    || bad "exit was $rc, expected 3 - a failure must still hold the pause"
export CZ_TEST_PY_RC=1
out=$(run_wrapper "$SRC"); rc=$?
[ "$rc" = 1 ] && ok "passes status 1 through too (not just 3)" \
    || bad "exit was $rc, expected 1"
unset CZ_TEST_PY_RC
called 'PYTHON ui=curses' \
    && ok "forces CYBERRECON_UI=curses, so the gfx front end can never be picked" \
    || bad "did not pin curses: $(calls)"
# -I must be the FIRST interpreter argument, so match it right after "argv=".
# Requiring a leading space here matched nothing: argv starts with -I itself.
called 'PYTHON .*argv=-I ' && ok "runs python with -I so PYTHONPATH cannot shadow the modules" \
    || bad "python is not isolated: $(calls)"
called "PYTHON .* $SRC" && ok "passes the vendored lib directory to the interpreter" \
    || bad "lib dir not passed: $(calls)"
called 'tui.entry()' && ok "calls upstream's entry point" || bad "does not call tui.entry(): $(calls)"
# Must match the interpreter invocation, not the word anywhere in the file: the
# comment above it also says "pycache_prefix", so a bare grep stayed green when
# the flag itself was deleted. Found by mutation testing. Comments are stripped
# first, and the match does not depend on `exec` - the wrapper stopped using exec
# when it began translating the exit status.
grep -vE '^[[:space:]]*#' "$WRAPPER" | grep -qE '"\$PY" .*-X pycache_prefix=' \
    && ok "caches bytecode outside the read-only lib dir" \
    || bad "no pycache_prefix on the interpreter line - every launch recompiles on this board"

# Missing nmap must be one clear line, not a curses screen that then errors.
rm -f "$MOCK/nmap"
out=$(run_wrapper "$SRC"); rc=$?
[ "$rc" = 1 ] && ok "exits 1 when nmap is absent" || bad "exit was $rc, expected 1"
case "$out" in *"nmap is not installed"*) ok "says nmap is missing" ;;
    *) bad "no clear message about nmap: $out" ;; esac
called 'PYTHON' && bad "started the UI even though nmap is missing" \
    || ok "does not start curses without nmap"
cat > "$MOCK/nmap" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK/nmap"
out=$(run_wrapper "$WORK/empty"); rc=$?
[ "$rc" = 1 ] && ok "exits 1 when the vendored source is missing" || bad "exit was $rc, expected 1"
case "$out" in *"missing vendored source"*) ok "says the source is missing" ;;
    *) bad "no clear message about the source: $out" ;; esac
called 'PYTHON' && bad "ran python against a missing source tree" \
    || ok "does not run python without the source"

echo "=== full mode: an explicit, fail-safe capability grant ==="
# The user chose full mode on 2026-12-13, reversing the original no-setcap call.
# The grant must be a SYMLINK to the real binary, never a copy: a copy is not
# refreshed by `apt upgrade nmap` and would silently keep an old privileged
# binary. With a symlink an upgrade replaces nmap and drops its caps, so the app
# degrades to limited mode on its own - fail-safe, not silently vulnerable.
cap_path=$(sed -n 's/^NMAP_CAP = "\([^"]*\)".*/\1/p' "$SRC/recon.py")
[ -n "$cap_path" ] && ok "upstream expects the capability binary at $cap_path" \
    || bad "cannot read NMAP_CAP from recon.py - the pin or upstream changed"
# Cross-check the path we create against the path upstream actually looks for.
# Hardcoding it here would let the two drift apart unnoticed.
want_link="ln -sfn /usr/bin/nmap \"\${ROOTFS_DIR}${cap_path}\""
grep -qF "$want_link" "$INSTALL" \
    && ok "creates that exact path as a symlink to the real nmap" \
    || bad "no symlink at the path recon.py looks for (wanted: $want_link)"
# Ignore comments: the rationale prose mentions copying nmap on purpose.
grep -vE '^[[:space:]]*#' "$INSTALL" | grep -qE '(^|[[:space:]])(cp|install)[[:space:]].*nmap' \
    && bad "01-run.sh copies nmap - a copy goes stale across upgrades" \
    || ok "nmap is symlinked, never copied"
grep -qF '/usr/sbin/setcap cap_net_raw,cap_net_admin,cap_net_bind_service+eip "${ROOTFS_DIR}/usr/bin/nmap"' "$INSTALL" \
    && ok "grants exactly the three caps to the rootfs nmap" \
    || bad "the setcap grant is missing or targets something else"
# Regression guard: inside on_chroot this can NEVER work. build.sh exports
# CAPSH_ARG=--drop=cap_setfcap, so the chroot cannot grant capabilities and the
# build dies with "unable to set CAP_SETFCAP effective capability". Hit 2026-12-13.
awk '/^on_chroot << /{inch=1} /^CHROOT$/{inch=0} inch && /setcap/{f=1} END{exit !f}' "$INSTALL" \
    && bad "setcap runs inside on_chroot - cap_setfcap is dropped there, the build will fail" \
    || ok "setcap runs host-side, where cap_setfcap is available"
# setcap/getcap live in /usr/sbin, which is not always on the chroot PATH.
grep -qE '^[[:space:]]*setcap ' "$INSTALL" \
    && bad "setcap called without its /usr/sbin path - may not resolve in the chroot" \
    || ok "setcap invoked by absolute path"
n=$(grep -cE '/usr/sbin/setcap ' "$INSTALL")
[ "$n" -eq 1 ] && ok "exactly one setcap grant in the stage (nmap only)" \
    || bad "expected 1 setcap grant, found $n - something else got capabilities"
# Non-comment lines only: prose mentioning sudo is not an escalation.
grep -vE '^[[:space:]]*#' "$WRAPPER" | grep -q 'sudo' \
    && bad "the wrapper escalates - the app itself must stay unprivileged" \
    || ok "the wrapper never escalates; only nmap carries caps"
grep -q 'FULL mode' "$SRC/UPSTREAM" \
    && ok "UPSTREAM documents the grant rather than the old limited-mode rationale" \
    || bad "UPSTREAM still describes limited mode - docs contradict the build"

echo "=== the build wires it up ==="
grep -qxF 'nmap' "$PKGS" \
    && ok "nmap is declared in 00-packages (immune to 07-trim's autoremove)" \
    || bad "nmap is not declared - autoremove could drop a menu entry's engine"
grep -qxF 'wavemon' "$PKGS" && bad "wavemon is still declared" || ok "wavemon is no longer declared"
# 01-run.sh aligns install targets with runs of spaces; compare against a
# whitespace-normalised copy so the assertion does not depend on column alignment.
INSTALL_NORM=$(sed 's/  */ /g' "$INSTALL")
for f in "0755 files/cz-recon:\${ROOTFS_DIR}/usr/local/bin/cz-recon" \
         "0644 files/cz-recon-src/tui.py:\${ROOTFS_DIR}/usr/local/lib/cz-recon/tui.py" \
         "0644 files/cz-recon-src/recon.py:\${ROOTFS_DIR}/usr/local/lib/cz-recon/recon.py" \
         "0644 files/cz-recon-src/i18n.py:\${ROOTFS_DIR}/usr/local/lib/cz-recon/i18n.py" \
         "0644 files/cz-recon-src/UPSTREAM:\${ROOTFS_DIR}/usr/local/lib/cz-recon/UPSTREAM" \
         "0644 files/cz-recon-src/LICENSE:\${ROOTFS_DIR}/usr/local/lib/cz-recon/LICENSE"; do
    mode=${f%% *}; rest=${f#* }; src=${rest%%:*}; dst=${rest#*:}
    printf '%s\n' "$INSTALL_NORM" | grep -qF "install -D -m $mode $src \"$dst\"" \
        && ok "installs $src ($mode)" || bad "missing install line for $src"
done

echo "=== the retired wavemon monitor cannot survive a cached rootfs ==="
# pi-gen reuses work/<IMG>/stage2/rootfs, which keeps files whose install lines
# disappeared and packages dropped from 00-packages. Without these the old
# monitor would still be on the image after the revert.
for p in /usr/local/bin/cz-wifi-monitor /usr/local/lib/cz-wavemon-run \
         /usr/local/lib/cz-wavemon-restore /etc/systemd/system/cz-wavemon.service; do
    grep -qF "\"\${ROOTFS_DIR}$p\"" "$INSTALL" \
        && ok "removes the retired $p" || bad "no rm for $p - a cached rootfs keeps it"
done
grep -q 'apt-get purge -y wavemon' "$INSTALL" \
    && ok "purges the wavemon package from a cached rootfs" \
    || bad "wavemon is not purged - dropping it from 00-packages does not uninstall it"
# The retirement lines above, and UPSTREAM's rationale, legitimately name
# wavemon - grepping the stage for the word matched the code that removes it.
# What must be gone is the feature itself: no shipped files, no menu entry.
wf=$(find "$FEAT" \( -name '*wavemon*' -o -name '*cz-wifi-monitor*' \) -print -quit)
[ -z "$wf" ] && ok "no wavemon files remain in the stage" || bad "still shipped: $wf"
grep -qiE 'wavemon|cz-wifi-monitor' "$THEMED" "$PLAIN" \
    && bad "a menu still points at the removed monitor" \
    || ok "neither menu references the removed monitor"

echo "=== both menus expose it identically ==="
net_labels() { awk '/^m_network\(\)/,/^\}/' "$1" | grep -oE '"[^"]+"' | tr '\n' ' '; }
net_cmds()   { awk '/^m_network\(\)/,/^\}/' "$1" | grep -oE "'[^']+'"  | tr '\n' ' '; }
tl=$(net_labels "$THEMED"); pl=$(net_labels "$PLAIN")
tc=$(net_cmds "$THEMED");   pc=$(net_cmds "$PLAIN")
[ -n "$tl" ] && [ "$tl" = "$pl" ] && ok "both menus list the same Network labels ($tl)" \
    || bad "menu labels drifted: themed=[$tl] plain=[$pl]"
[ "$tc" = "$pc" ] && ok "both menus bind the same Network commands" \
    || bad "menu commands drifted: themed=[$tc] plain=[$pc]"
printf '%s\n' "$tl" | grep -qF '"Net Recon"' && ok "the entry is labelled Net Recon" \
    || bad "no Net Recon label: $tl"
printf '%s\n' "$tc" | grep -qF "'cz-recon'" && ok "and it runs cz-recon" \
    || bad "Net Recon does not call cz-recon: $tc"
# Row budget: box + title + status + separator + "0 Back" is 6 rows against a
# 14-row panel (13 under tmux), so a submenu can carry at most 8 entries.
# Count matching LINES, not words: labels contain spaces ("Eth Tool"), so
# `wc -w` on the joined label list overcounts and passes a budget it should fail.
n=$(awk '/^m_network\(\)/,/^\}/' "$THEMED" | grep -coE '"[^"]+"')
[ "$n" -eq 4 ] && ok "Network has exactly the 4 entries expected" \
    || bad "expected 4 Network entries, counted $n - the counter or the menu changed"
[ "$n" -le 8 ] && ok "$n entries fits the 14-row panel budget (max 8)" \
    || bad "$n entries would overflow the 14-row panel"

echo
if [ "$fail" = 0 ]; then echo "CZ-RECON OK"; else echo "CZ-RECON PROBLEM"; exit 1; fi
