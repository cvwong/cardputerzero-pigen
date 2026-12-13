#!/bin/bash
# E2E test for the Network -> WiFi Monitor entry (wavemon on the external display).
#
# wavemon cannot run usefully on the panel: at 53 columns its Info and Network
# windows are cut off and its F1-F10 key bar falls off-screen, so there is no way
# to quit it. Measured on hardware 2026-12-05 - tty2 is 320x90 and renders every
# window plus the key bar. So it runs on tty2 through a unit that owns the
# terminal, which puts all the interesting behaviour in the plumbing: which radio
# gets selected, who owns tty2, what happens when the unit stops, and whether it
# can ever start at boot and steal the monitor console from the login prompt.
#
# Mocks reproduce real command output rather than a tidied-up version; see the
# note in tests/cz-panel-reinit.sh for what that cost the last time.
# Run: bash tests/cz-wavemon.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
FEAT="$HERE/../stage2/06-cpz-features"
RUNSCRIPT="$FEAT/files/cz-wavemon-run"
RESTORE="$FEAT/files/cz-wavemon-restore"
LAUNCHER="$FEAT/files/cz-wifi-monitor"
UNIT="$FEAT/files/cz-wavemon.service"
PKGS="$FEAT/00-packages"
INSTALL="$FEAT/01-run.sh"
THEMED="$FEAT/files/cz-menu-theme"
PLAIN="$FEAT/files/cz-menu"

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
MOCK="$WORK/bin"; mkdir -p "$MOCK"
export CZ_TEST_CALLS="$WORK/calls.log"

# Real `nmcli -t -f DEVICE,TYPE,STATE device` shape: colon-separated, and the
# STATE field can contain a space and parentheses ("connected (externally)").
cat > "$MOCK/nmcli" <<'EOF'
#!/bin/bash
[ -n "${CZ_TEST_NMRI:-}" ] && printf '%s\n' "$CZ_TEST_NMRI"
exit 0
EOF
cat > "$MOCK/wavemon" <<'EOF'
#!/bin/bash
printf 'WAVEMON %s\n' "$*" >> "$CZ_TEST_CALLS"
exit 0
EOF
cat > "$MOCK/chvt" <<'EOF'
#!/bin/bash
printf 'CHVT %s\n' "$*" >> "$CZ_TEST_CALLS"
exit 0
EOF
cat > "$MOCK/systemctl" <<'EOF'
#!/bin/bash
printf 'SYSTEMCTL %s\n' "$*" >> "$CZ_TEST_CALLS"
exit "${CZ_TEST_SYSTEMCTL_RC:-0}"
EOF
cat > "$MOCK/sudo" <<'EOF'
#!/bin/bash
printf 'SUDO %s\n' "$*" >> "$CZ_TEST_CALLS"
# Real sudo runs the command it was given. A mock that only recorded and exited
# would never execute the `sh -c '...'` payload, so the systemctl calls inside it
# would go unobserved and the ordering assertions would test nothing.
[ "${CZ_TEST_SUDO_RC:-0}" = 0 ] || exit "${CZ_TEST_SUDO_RC}"
exec "$@"
EOF
cat > "$MOCK/logger" <<'EOF'
#!/bin/bash
printf 'LOGGER %s\n' "$*" >> "$CZ_TEST_CALLS"
exit 0
EOF
# cz-wavemon-run sleeps 5s on the no-radio path; that wait tests nothing.
cat > "$MOCK/sleep" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$MOCK"/*
# Without this the scripts find the real chvt/systemctl/sudo and act on the host.
export PATH="$MOCK:$PATH"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
calls() { cat "$CZ_TEST_CALLS" 2>/dev/null; }
called() { calls | grep -q "$1"; }
# run_iface <nmcli output>
run_iface() {
    : > "$CZ_TEST_CALLS"
    CZ_TEST_NMRI="$1" CZ_WAVEMON_BIN="$MOCK/wavemon" bash "$RUNSCRIPT" 2>&1
}

echo "=== it monitors the radio that is actually associated ==="
# The board has two radios and NetworkManager was seen holding the association on
# wlan1 while wlan0 sat disconnected, so "first wifi device" is the wrong pick.
out=$(run_iface 'wlan0:wifi:disconnected
wlan1:wifi:connected
lo:loopback:connected (externally)
eth0:ethernet:unavailable')
called 'WAVEMON -i wlan1' && ok "picks the connected wlan1 even when wlan0 is listed first" \
    || bad "did not prefer the connected radio: $out"
# wavemon is a curses app writing to the terminal, so its own output never reaches
# journald. Without this log a failed launch is invisible bar ExecMainStatus.
called 'LOGGER -t cz-wavemon' && ok "logs the chosen interface to the journal" \
    || bad "no journal record of which radio was selected: $(calls)"
out=$(run_iface 'wlan1:wifi:connected
wlan0:wifi:disconnected')
called 'WAVEMON -i wlan1' && ok "still picks wlan1 when it is listed first" \
    || bad "interface selection depends on listing order: $out"

echo "=== no association: fall back to any radio rather than giving up ==="
out=$(run_iface 'wlan0:wifi:disconnected
wlan1:wifi:disconnected
eth0:ethernet:unavailable')
called 'WAVEMON -i wlan0' && ok "falls back to the first wifi device" \
    || bad "did not fall back to an unassociated radio: $out"

echo "=== no radio at all: say so and do not exec wavemon ==="
out=$(run_iface 'lo:loopback:connected (externally)
eth0:ethernet:unavailable'); rc=$?
[ "$rc" = 1 ] && ok "exits 1 so the unit reports failure" || bad "exit was $rc, expected 1"
called 'WAVEMON' && bad "ran wavemon with no interface to monitor" \
    || ok "does not exec wavemon without a radio"
case "$out" in *"no wifi device found"*) ok "tells the user there is no radio" ;;
    *) bad "no message when there is no radio: $out" ;; esac

echo "=== on exit the monitor is put back the way it was found ==="
: > "$CZ_TEST_CALLS"
CZ_TEST_SYSTEMCTL_RC=0 bash "$RESTORE" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "exits 0" || bad "exit was $rc; a failing ExecStopPost marks the unit failed"
called 'CHVT 1' && ok "returns the console to the panel" || bad "did not chvt back to tty1"
called 'SYSTEMCTL start --no-block getty@tty2.service' \
    && ok "restores the monitor login prompt" \
    || bad "left tty2 without a getty - the monitor would be dead afterwards"
# The deadlock regression: a synchronous start here cannot complete while this
# unit is still deactivating, and the unit cannot finish until ExecStopPost
# returns. Observed as "State 'stop-post' timed out" after 90s on hardware.
grep -q 'systemctl start --no-block getty@tty2' "$RESTORE" \
    && ok "queues the getty restart with --no-block, so ExecStopPost cannot block the stop" \
    || bad "the getty restart is synchronous - that is what deadlocked stop-post"
: > "$CZ_TEST_CALLS"
CZ_TEST_SYSTEMCTL_RC=1 bash "$RESTORE" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "still exits 0 when restarting getty fails" \
    || bad "exit was $rc - a getty restart failure must not mask wavemon's own status"

echo "=== the launcher starts the unit before switching the display ==="
: > "$CZ_TEST_CALLS"
CZ_TEST_SUDO_RC=0 bash "$LAUNCHER" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "exits 0 on success" || bad "exit was $rc"
called 'SYSTEMCTL stop getty@tty2.service' && ok "stops the monitor getty so the unit can own tty2" \
    || bad "did not stop getty@tty2 - it would fight wavemon for the terminal"
called 'SYSTEMCTL start cz-wavemon.service' && ok "starts the unit" \
    || bad "did not start cz-wavemon.service"
called 'CHVT 2' && ok "switches the display to the monitor" || bad "never switched to tty2"
stop_line=$(calls | grep -n 'SYSTEMCTL stop getty@tty2' | cut -d: -f1 | head -1)
start_line=$(calls | grep -n 'SYSTEMCTL start cz-wavemon' | cut -d: -f1 | head -1)
chvt_line=$(calls | grep -n 'CHVT 2' | cut -d: -f1 | head -1)
if [ -n "$stop_line" ] && [ -n "$start_line" ] && [ -n "$chvt_line" ] \
   && [ "$stop_line" -lt "$start_line" ] && [ "$start_line" -lt "$chvt_line" ]; then
    ok "orders stop-getty -> start-unit -> chvt (a switch before the start shows a dead tty2)"
else
    bad "ordering wrong: stop=$stop_line start=$start_line chvt=$chvt_line"
fi
: > "$CZ_TEST_CALLS"
CZ_TEST_SUDO_RC=1 bash "$LAUNCHER" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && ok "exits 1 when the unit will not start" || bad "exit was $rc, expected 1"
called 'CHVT' && bad "switched to tty2 even though the unit failed to start" \
    || ok "does not switch the display when the start failed"
called 'SUDO systemctl start getty@tty2.service' \
    && ok "puts the monitor getty back after a failed start" \
    || bad "left the monitor with nothing on it after a failed start"

echo "=== the unit owns tty2 and cannot start at boot ==="
grep -q '^Type=simple$' "$UNIT" && ok "Type=simple" || bad "not Type=simple"
grep -q '^TTYPath=/dev/tty2$' "$UNIT" && ok "bound to /dev/tty2" || bad "TTYPath is not /dev/tty2"
for k in TTYReset TTYVHangup; do
    grep -q "^$k=yes$" "$UNIT" && ok "$k=yes" || bad "$k is not yes"
done
for k in StandardInput StandardOutput StandardError; do
    grep -q "^$k=tty$" "$UNIT" && ok "$k=tty" || bad "$k is not tty - wavemon would not see the terminal"
done
# Must be ABSENT. Conflicts=getty@tty2 plus an ExecStopPost that restarts that
# same getty is a deadlock: the start job waits for this unit to finish stopping,
# and the stop waits for ExecStopPost. Seen on hardware as "State 'stop-post'
# timed out. Terminating." after 90s, panel frozen on "press any key" throughout.
grep -q '^Conflicts=' "$UNIT" \
    && bad "Conflicts= is back - it deadlocks against the ExecStopPost getty restart" \
    || ok "no Conflicts= (the launcher stops the getty explicitly instead)"
grep -q '^ExecStart=/usr/local/lib/cz-wavemon-run$' "$UNIT" \
    && ok "ExecStart matches the installed helper" || bad "ExecStart path wrong"
grep -q '^ExecStopPost=/usr/local/lib/cz-wavemon-restore$' "$UNIT" \
    && ok "ExecStopPost matches the installed restore helper" || bad "ExecStopPost path wrong"
# The one property that must stay absent: with an [Install] section someone will
# enable it, and it would take the monitor console from the login prompt at boot.
grep -q '^\[Install\]' "$UNIT" && bad "has an [Install] section - it could be enabled at boot" \
    || ok "no [Install] section, so it can never be enabled"
grep -q 'WantedBy=' "$UNIT" && bad "WantedBy present - it would start at boot" \
    || ok "no WantedBy"
grep -q '^Restart=always' "$UNIT" && bad "Restart=always would fight the getty for tty2" \
    || ok "does not auto-restart"

echo "=== the build wires it up ==="
grep -qxF 'wavemon' "$PKGS" \
    && ok "wavemon is declared in 00-packages (immune to 07-trim's autoremove)" \
    || bad "wavemon is not declared - autoremove could drop a menu entry's binary"
# 01-run.sh aligns its install targets with runs of spaces, so compare against a
# whitespace-normalised copy; matching the raw line makes the assertion depend on
# column alignment that nobody intends to guarantee.
INSTALL_NORM=$(sed 's/  */ /g' "$INSTALL")
for f in "0755 files/cz-wifi-monitor:\${ROOTFS_DIR}/usr/local/bin/cz-wifi-monitor" \
         "0755 files/cz-wavemon-run:\${ROOTFS_DIR}/usr/local/lib/cz-wavemon-run" \
         "0755 files/cz-wavemon-restore:\${ROOTFS_DIR}/usr/local/lib/cz-wavemon-restore" \
         "0644 files/cz-wavemon.service:\${ROOTFS_DIR}/etc/systemd/system/cz-wavemon.service"; do
    mode=${f%% *}; rest=${f#* }; src=${rest%%:*}; dst=${rest#*:}
    printf '%s\n' "$INSTALL_NORM" | grep -qF "install -D -m $mode $src \"$dst\"" \
        && ok "installs $src ($mode)" || bad "missing install line for $src"
done
grep -q 'systemctl enable cz-wavemon.service' "$INSTALL" \
    && bad "the unit is enabled in the image - it would take tty2 at every boot" \
    || ok "the unit is installed but deliberately not enabled"

echo "=== both menus expose it identically ==="
# The two menus are kept in step on purpose; a drift here means the fallback menu
# silently loses a feature the themed one has.
net_labels() { awk '/^m_network\(\)/,/^\}/' "$1" | grep -oE '"[^"]+"' | tr '\n' ' '; }
net_cmds()   { awk '/^m_network\(\)/,/^\}/' "$1" | grep -oE "'[^']+'"  | tr '\n' ' '; }
tl=$(net_labels "$THEMED"); pl=$(net_labels "$PLAIN")
tc=$(net_cmds "$THEMED");   pc=$(net_cmds "$PLAIN")
[ -n "$tl" ] && [ "$tl" = "$pl" ] && ok "both menus list the same Network labels ($tl)" \
    || bad "menu labels drifted: themed=[$tl] plain=[$pl]"
[ "$tc" = "$pc" ] && ok "both menus bind the same Network commands" \
    || bad "menu commands drifted: themed=[$tc] plain=[$pc]"
printf '%s\n' "$tl" | grep -qF '"WiFi Monitor"' && ok "the entry is labelled WiFi Monitor" \
    || bad "no WiFi Monitor label: $tl"
printf '%s\n' "$tc" | grep -qF "'cz-wifi-monitor'" && ok "and it runs cz-wifi-monitor" \
    || bad "WiFi Monitor does not call cz-wifi-monitor: $tc"
# Row budget: box + title + status + separator + "0 Back" is 6 rows against a
# 14-row panel (13 under tmux), so a submenu can carry at most 8 entries.
# Count matching LINES, not words: labels contain spaces ("Eth Tool"), so
# `wc -w` on the joined label list overcounts and passes a budget it should fail.
n=$(awk '/^m_network\(\)/,/^\}/' "$THEMED" | grep -coE '"[^"]+"')
[ "$n" -eq 3 ] && ok "Network has exactly the 3 entries expected" \
    || bad "expected 3 Network entries, counted $n - the counter or the menu changed"
[ "$n" -le 8 ] && ok "$n entries fits the 14-row panel budget (max 8)" \
    || bad "$n entries would overflow the 14-row panel"

echo
if [ "$fail" = 0 ]; then echo "CZ-WAVEMON OK"; else echo "CZ-WAVEMON PROBLEM"; exit 1; fi
