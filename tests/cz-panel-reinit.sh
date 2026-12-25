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
# journalctl/date/uptime mocked to place the boot at a chosen distance from the
# last one.
#
# THE MOCKS MUST REPRODUCE REAL OUTPUT FORMAT, not an idealised one. The first
# version of this test had journalctl print an integer timestamp and every
# assertion passed, while the real `journalctl -o short-unix` on systemd 257
# prints "1796304807.948585" - the script's ^[0-9]+$ match rejected it, prev came
# back empty, the bias-toward-acting branch fired, and the panel blinked on every
# boot. Only running it on the device exposed that.
# Run: bash tests/cz-panel-reinit.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
SCRIPT="$ROOT/stage2/05-cardputerzero/files/panel-reinit"
UNIT="$ROOT/stage2/05-cardputerzero/files/cz-panel-reinit.service"
FIRSTBOOT="$ROOT/stage2/06-cpz-features/files/cz-firstboot.service"
INSTALL="$ROOT/stage2/05-cardputerzero/01-run.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MOCK="$WORK/bin"; mkdir -p "$MOCK"
SYS="$WORK/sys"; BLD="$WORK/backlight"; UPT="$WORK/uptime"
export CZ_TEST_CALLS="$WORK/calls.log"

# cz-panel-reinit invokes python3 as `python3 - <fb> <settle>` with the program on
# stdin, so the ioctl constants are in the PROGRAM, not the args. Record both: the
# fb argument, and the ioctl sequence read off stdin.
cat > "$MOCK/python3" <<'EOF'
#!/bin/bash
prog=$(cat)
printf 'PYCALL fb=%s settle=%s\n' "$2" "$3" >> "$CZ_TEST_CALLS"
printf '%s\n' "$prog" | grep -oE 'ioctl\(fd, 0x4611, [0-9]+\)' >> "$CZ_TEST_CALLS"
exit "${CZ_TEST_PY_RC:-0}"
EOF
# Real `journalctl -b -1 -n 1 -o short-unix` output: fractional seconds, then host,
# unit and message. The fraction is the point - see the header.
cat > "$MOCK/journalctl" <<'EOF'
#!/bin/bash
[ -n "${CZ_TEST_PREV:-}" ] && echo "${CZ_TEST_PREV}.948585 czero-test kernel: powerfail-suo powerfail: set backlight brightness to 0"
exit 0
EOF
cat > "$MOCK/zeddate" <<'EOF'
#!/bin/bash
echo "${CZ_TEST_NOW:-0}"
EOF
chmod +x "$MOCK"/*
# Without this the script finds the REAL python3 and issues real FBIOBLANK ioctls
# against the host's own /dev/fb0 - which blanks the workstation's display, while
# every cycle assertion fails with an empty call log.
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
# run <prev-stamp> <now-stamp> [threshold] [uptime-secs]
# uptime defaults to 30s: the service runs early in boot, before getty@tty1.
run() {
    : > "$CZ_TEST_CALLS"; bl_reset
    printf '%s.12 1796300000.00\n' "${4:-30}" > "$UPT"
    CZ_TEST_PREV="$1" CZ_TEST_NOW="$2" \
    CZ_PANEL_SYSFS="$SYS" CZ_PANEL_BACKLIGHT="$BLD" \
    CZ_PANEL_JOURNALCTL="$MOCK/journalctl" CZ_PANEL_DATE="$MOCK/zeddate" \
    CZ_PANEL_UPTIME_FILE="$UPT" \
    CZ_PANEL_COLD_SECONDS="${3:-600}" CZ_PANEL_BLANK_SETTLE=0.4 \
    bash "$SCRIPT" 2>&1
}

NOW=1764000000
sys_reset; mkfb fb0 '320,170'

echo "=== off long enough -> cycle the panel ==="
out=$(run $((NOW - 3600)) "$NOW")
cycled && ok "cycles after a long power-off" || bad "did not cycle after a long power-off: $out"
case "$out" in *"past the 600s threshold"*) ok "logs the decision and the measured gap" ;;
    *) bad "decision not logged: $out" ;; esac
case "$out" in *"off for 3570s"*) ok "gap is exact: now(30s uptime) - boot - prev = 3570s" ;;
    *) bad "gap arithmetic wrong: $out" ;; esac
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

echo "=== the fractional timestamp is parsed (regression) ==="
# With the fraction rejected, prev is empty and the bias branch cycles even for a
# two-second power-off. Assert the number, not just the decision.
out=$(run $((NOW - 100)) "$NOW" 600 30)
# gap = (now - uptime) - prev = (NOW-30) - (NOW-100) = 70
case "$out" in *"off for 70s"*) ok "fractional stamp parsed: gap = 70s" ;;
    *) bad "fractional stamp not parsed - the gap was not computed: $out" ;; esac
cycled && bad "cycled after only 70s off - the fractional stamp was rejected" \
       || ok "correctly skips a 70s power-off"

echo "=== the gap is boot-relative, not wall-clock (regression) ==="
# Same 30s power-off, but the script runs two hours into the current boot. Off a
# wall clock this reads as a 7230s gap and cycles; measured from boot start it is
# still 30s and must skip. This is what made a manual run blink the panel.
out=$(run $((NOW - 7230)) "$NOW" 600 7200)
case "$out" in *"off for 30s"*) ok "boot-relative gap is 30s even 2h into the boot" ;;
    *) bad "gap is not boot-relative: $out" ;; esac
cycled && bad "used the wall clock - a long-running boot always looks cold" \
       || ok "does not cycle when the boot itself is old but the power-off was short"

echo "=== off only briefly -> leave the panel alone ==="
out=$(run $((NOW - 60)) "$NOW" 600 0)
cycled && bad "cycled after only 60s off - every quick reboot would blink: $out" \
       || ok "does not cycle after a 60s power-off"
case "$out" in *"within the 600s threshold"*) ok "logs that it skipped, and why" ;;
    *) bad "skip not logged: $out" ;; esac

echo "=== the threshold boundary is inclusive ==="
out=$(run $((NOW - 600)) "$NOW" 600 0); cycled && bad "cycled at exactly the threshold" || ok "gap == threshold skips (<=)"
out=$(run $((NOW - 601)) "$NOW" 600 0); cycled || bad "did not cycle one second past the threshold"
cycled && ok "gap == threshold+1 cycles"

echo "=== the threshold is configurable ==="
out=$(run $((NOW - 120)) "$NOW" 60 0)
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
# No readable uptime: cannot compute a boot-relative gap at all. Invoked directly
# rather than through run(), which always writes a valid uptime file.
: > "$CZ_TEST_CALLS"; bl_reset
out=$(CZ_TEST_PREV=$((NOW - 3600)) CZ_TEST_NOW="$NOW" \
      CZ_PANEL_SYSFS="$SYS" CZ_PANEL_BACKLIGHT="$BLD" \
      CZ_PANEL_JOURNALCTL="$MOCK/journalctl" CZ_PANEL_DATE="$MOCK/zeddate" \
      CZ_PANEL_UPTIME_FILE="$WORK/nonexistent" bash "$SCRIPT" 2>&1)
cycled && ok "cycles when /proc/uptime cannot be read" || bad "skipped with no readable uptime: $out"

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
grep -qE '^Before=(.* )?getty@tty1\.service( .*)?$' "$UNIT" \
    && ok "ordered before getty@tty1, so the banner is drawn after the panel is known good" \
    || bad "not ordered before getty@tty1 - the login banner would be blinked away"
# On a first boot getty never draws the prompt: cz-firstboot does, and that unit
# is only ordered Before=getty@tty1 itself. Without this edge the two are
# siblings here (both After=cz-splash, both Before=getty@tty1), so systemd runs
# the blink concurrently with the Username/Password prompt - on the device
# 2026-12-24, cz-splash unblanked at 16:26:08.60 and the cycle logged at
# 16:26:09.71. A fresh flash always reaches the cycle, so it was every first
# boot, not a race that occasionally won. Position in the list is not pinned:
# either order of the two units expresses the same edge.
grep -qE '^Before=(.* )?cz-firstboot\.service( .*)?$' "$UNIT" \
    && ok "ordered before cz-firstboot, so the blink lands before the prompt is painted" \
    || bad "not ordered before cz-firstboot - the blink races the first-boot prompt"
# One-directional only. Before= back the other way is an ordering cycle, which
# systemd resolves by dropping an edge arbitrarily and logging "Found ordering
# cycle" - the guarantee would then be gone but the units would still start.
# (After=cz-panel-reinit in cz-firstboot would be redundant, not a cycle.)
grep -qE '^Before=.*cz-panel-reinit' "$FIRSTBOOT" \
    && bad "cz-firstboot is ordered Before=cz-panel-reinit - that is an ordering cycle" \
    || ok "cz-firstboot carries no edge back, so the ordering stays acyclic"
# The edge is free on a normal boot only because firstboot is condition-gated.
# Lose the condition and every boot would serialise the prompt behind the blink.
grep -qF 'ConditionPathExists=!/var/lib/cz/firstboot-done' "$FIRSTBOOT" \
    && ok "cz-firstboot is condition-gated, so the edge orders nothing once provisioned" \
    || bad "cz-firstboot lost its condition: every boot would wait for the blink"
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
