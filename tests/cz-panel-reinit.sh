#!/bin/bash
# E2E test for panel-reinit, the cold-boot dark-panel recovery.
#
# The panel can come up completely dark on the first power-on after a long
# power-off while every sysfs indicator reads healthy, and nothing in software can
# tell a dark panel from a good one - so the script has to GUESS from how long the
# device was off. That guess is the entire behaviour, and getting it wrong in
# either direction is user-visible: skip when it should act and the device needs a
# human with an SSH session, act when it should skip and every boot blinks.
#
# So the decision table is tested directly through the seams, with python3 mocked
# to record the ioctls actually requested (as cz-splash-unblank-e2e.sh does) and
# journalctl/date mocked to place the boot at a chosen distance from the last one.
# Run: bash tests/cz-panel-reinit.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
SCRIPT="$ROOT/stage2/05-cardputerzero/files/panel-reinit"
UNIT="$ROOT/stage2/05-cardputerzero/files/cz-panel-reinit.service"
INSTALL="$ROOT/stage2/05-cardputerzero/01-run.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MOCK="$WORK/bin"; mkdir -p "$MOCK"
SYS="$WORK/sys"; BLD="$WORK/backlight"
export CZ_TEST_CALLS="$WORK/calls.log"

# cz-camera/panel-reinit invoke python3 as `python3 - <fb> <settle>` with the
# program on stdin, so the ioctl constants are in the PROGRAM, not the args.
# Record both: the fb argument, and the ioctl sequence read off stdin.
cat > "$MOCK/python3" <<'EOF'
#!/bin/bash
prog=$(cat)
printf 'PYCALL fb=%s settle=%s\n' "$2" "$3" >> "$CZ_TEST_CALLS"
printf '%s\n' "$prog" | grep -oE 'ioctl\(fd, 0x4611, [0-9]+\)' >> "$CZ_TEST_CALLS"
exit "${CZ_TEST_PY_RC:-0}"
EOF
# The previous boot's last realtime stamp; empty means "no previous boot".
cat > "$MOCK/journalctl" <<'EOF'
#!/bin/bash
[ -n "${CZ_TEST_PREV:-}" ] && echo "${CZ_TEST_PREV} czero-test kernel: last line of the previous boot"
exit 0
EOF
cat > "$MOCK/zeddate" <<'EOF'
#!/bin/bash
echo "${CZ_TEST_NOW:-0}"
EOF
chmod +x "$MOCK"/*
# Without this the script finds the REAL python3 and issues real FBIOBLANK ioctls
# against the host's own /dev/fb0 - which blanks the workstation's display, and
# leaves the mock's call log empty so every assertion about the cycle fails.
export PATH="$MOCK:$PATH"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
calls() { cat "$CZ_TEST_CALLS" 2>/dev/null; }
cycled() { calls | grep -q '^PYCALL'; }
sys_reset() { rm -rf "$SYS"; mkdir -p "$SYS"; }
mkfb() { mkdir -p "$SYS/$1"; printf '%s' "$2" > "$SYS/$1/virtual_size"; printf '%s' "${3:-0}" > "$SYS/$1/blank"; }
bl_reset() { rm -rf "$BLD"; mkdir -p "$BLD"
             printf '100' > "$BLD/max_brightness"; printf '0' > "$BLD/brightness"; printf '0' > "$BLD/bl_power"; }
# run <prev-stamp> <now-stamp> [threshold]
run() {
    : > "$CZ_TEST_CALLS"; bl_reset
    CZ_TEST_PREV="$1" CZ_TEST_NOW="$2" \
    CZ_PANEL_SYSFS="$SYS" CZ_PANEL_BACKLIGHT="$BLD" \
    CZ_PANEL_JOURNALCTL="$MOCK/journalctl" CZ_PANEL_DATE="$MOCK/zeddate" \
    CZ_PANEL_COLD_SECONDS="${3:-600}" CZ_PANEL_BLANK_SETTLE=0.4 \
    bash "$SCRIPT" 2>&1
}

NOW=1764000000
sys_reset; mkfb fb0 '320,170'

echo "=== off long enough -> cycle the panel ==="
out=$(run $((NOW - 3600)) "$NOW")
cycled && ok "cycles after a 3600s power-off" || bad "did not cycle after a long power-off: $out"
case "$out" in *"past the 600s threshold"*) ok "logs the decision and the measured gap" ;;
    *) bad "decision not logged: $out" ;; esac
case "$(calls)" in *"PYCALL fb=/dev/fb0"*) ok "cycles the resolved panel device" ;;
    *) bad "wrong device: $(calls | grep PYCALL)" ;; esac
# Order matters: powerdown first, then unblank. Reversed would leave the panel off.
seq=$(calls | grep -oE '0x4611, [04]' | tr '\n' ' ')
[ "$seq" = "0x4611, 4 0x4611, 0 " ] && ok "ioctl order is powerdown(4) then unblank(0)" \
    || bad "ioctl sequence wrong: [$seq]"
[ "$(cat "$BLD/brightness")" = "100" ] && ok "brightness re-asserted to max afterwards" \
    || bad "brightness left at $(cat "$BLD/brightness")"
case "$out" in *"panel-reinit:"*"post-state:"*) ok "logs the post-state for the next diagnosis" ;;
    *) bad "no post-state logged: $out" ;; esac

echo "=== off only briefly -> leave the panel alone ==="
out=$(run $((NOW - 60)) "$NOW")
cycled && bad "cycled after only 60s off - every quick reboot would blink: $out" \
       || ok "does not cycle after a 60s power-off"
case "$out" in *"within the 600s threshold"*) ok "logs that it skipped, and why" ;;
    *) bad "skip not logged: $out" ;; esac

echo "=== the threshold boundary is inclusive ==="
out=$(run $((NOW - 600)) "$NOW"); cycled && bad "cycled at exactly the threshold" || ok "gap == threshold skips (<=)"
out=$(run $((NOW - 601)) "$NOW"); cycled || bad "did not cycle one second past the threshold"
cycled && ok "gap == threshold+1 cycles"

echo "=== the threshold is configurable ==="
out=$(run $((NOW - 120)) "$NOW" 60)
cycled && ok "a 60s threshold makes a 120s gap cold" || bad "CZ_PANEL_COLD_SECONDS ignored"

echo "=== bias toward acting when the gap cannot be trusted ==="
# No previous boot at all: a fresh flash, which is by definition a cold boot.
out=$(run "" "$NOW")
cycled && ok "cycles when there is no previous boot (fresh flash)" || bad "skipped with no previous boot: $out"
case "$out" in *"no previous boot readable"*) ok "says why" ;; *) bad "reason not logged: $out" ;; esac
# Clock moved backwards: implausible, so act rather than risk a dark panel.
out=$(run $((NOW + 5000)) "$NOW")
cycled && ok "cycles on a negative gap (clock moved backwards)" || bad "skipped on an implausible gap: $out"
case "$out" in *"implausible"*) ok "says why" ;; *) bad "implausible gap not logged: $out" ;; esac

echo "=== the panel is resolved by size, never by index ==="
# The index is not stable across boots: fb0 has been both panel-mipi-dbid and
# vc4drmfb. Cycling the wrong fb would blink the monitor and leave the panel dark.
sys_reset; mkfb fb0 '1920,1080'; mkfb fb1 '320,170'
run $((NOW - 3600)) "$NOW" >/dev/null
case "$(calls)" in *"PYCALL fb=/dev/fb1"*) ok "cycles fb1 when HDMI holds fb0" ;;
    *) bad "wrong fb when the panel is not fb0: $(calls | grep PYCALL)" ;; esac
sys_reset; mkfb fb0 '1920,1080'; mkfb fb1 '1920,1080'; mkfb fb2 '170,320'
run $((NOW - 3600)) "$NOW" >/dev/null
case "$(calls)" in *"PYCALL fb=/dev/fb2"*) ok "recognises a rotated 170,320 panel on fb2" ;;
    *) bad "rotated panel not found: $(calls | grep PYCALL)" ;; esac
sys_reset; mkfb fb0 '1920,1080'
out=$(run $((NOW - 3600)) "$NOW")
cycled && bad "cycled a framebuffer that is not the panel" || ok "does nothing when no panel fb exists"
case "$out" in *"no 320x170 panel framebuffer"*) ok "says why" ;; *) bad "reason not logged: $out" ;; esac
sys_reset; mkfb fb0 '320,170'

echo "=== a failed ioctl is reported, not swallowed ==="
# Exported, not prefixed: VAR=x before a function call does not reliably reach the
# mock that the function's child spawns.
export CZ_TEST_PY_RC=1
out=$(run $((NOW - 3600)) "$NOW"); rc=$?
unset CZ_TEST_PY_RC
[ "$rc" = 1 ] && ok "exits non-zero so systemd records the failure" || bad "exit was $rc, expected 1"
case "$out" in *"FBIOBLANK cycle"*"failed"*) ok "logs that the cycle failed" ;;
    *) bad "failure not logged: $out" ;; esac

echo "=== the unit is ordered so the blink lands on an empty console ==="
grep -q '^Type=oneshot$' "$UNIT" && ok "Type=oneshot" || bad "not a oneshot service"
grep -q '^ExecStart=/usr/lib/cardputerzero/panel-reinit$' "$UNIT" \
    && ok "ExecStart matches the install path" || bad "ExecStart does not match the install path"
for u in lcd-console.service cz-splash.service; do
    grep -q "^After=.*$u" "$UNIT" && ok "ordered after $u (panel fb exists, console mapped)" \
        || bad "not ordered after $u"
done
grep -q '^Before=getty@tty1.service$' "$UNIT" \
    && ok "ordered before getty@tty1, so the banner is drawn after the panel is known good" \
    || bad "not ordered before getty@tty1 - the login banner would be blinked away"
grep -q '^StandardOutput=journal$' "$UNIT" \
    && ok "output goes to the journal (the original defect was invisible)" \
    || bad "output is not journalled"
grep -q '^TimeoutStartSec=' "$UNIT" \
    && ok "bounded by TimeoutStartSec, so it cannot hold the login prompt" \
    || bad "no TimeoutStartSec - a hang would delay getty"
grep -q '^DefaultDependencies=no$' "$UNIT" \
    && bad "DefaultDependencies=no would drop the normal sysinit ordering this unit relies on" \
    || ok "keeps default dependencies"

echo "=== the build installs and enables it ==="
grep -qF 'install -D -m 0755 files/panel-reinit "${ROOTFS_DIR}/usr/lib/cardputerzero/panel-reinit"' "$INSTALL" \
    && ok "script installed 0755 to /usr/lib/cardputerzero" || bad "script not installed correctly"
grep -qF 'install -D -m 0644 files/cz-panel-reinit.service "${ROOTFS_DIR}/etc/systemd/system/cz-panel-reinit.service"' "$INSTALL" \
    && ok "unit installed 0644 to /etc/systemd/system" || bad "unit not installed correctly"
grep -q '^systemctl enable cz-panel-reinit.service$' "$INSTALL" \
    && ok "unit is enabled in the image" || bad "unit is never enabled - it would not run"

echo
if [ "$fail" = 0 ]; then echo "CZ-PANEL-REINIT OK"; else echo "CZ-PANEL-REINIT PROBLEM"; exit 1; fi
