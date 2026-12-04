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
# Two things are tested: the decision table, and WHICH recovery action is taken.
# The driver's own sysfs reset hook is preferred because it re-sends the init blob
# unconditionally and invisibly; the FBIOBLANK cycle is only a fallback, and it
# blanks the panel. Asserting that the hook is used and python3 is NOT called is
# what keeps the no-flicker property from regressing.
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
INSTALL="$ROOT/stage2/05-cardputerzero/01-run.sh"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MOCK="$WORK/bin"; mkdir -p "$MOCK"
SYS="$WORK/sys"; BLD="$WORK/backlight"; UPT="$WORK/uptime"
SPIDRV="$WORK/spidrv"; SPIDEV="$WORK/spidev"
export CZ_TEST_CALLS="$WORK/calls.log"

# The fallback invokes python3 as `python3 - <fb> <settle>` with the program on
# stdin, so the ioctl constants are in the PROGRAM, not the args. Record both.
cat > "$MOCK/python3" <<'EOF'
#!/bin/bash
prog=$(cat)
printf 'PYCALL fb=%s settle=%s\n' "$2" "$3" >> "$CZ_TEST_CALLS"
printf '%s\n' "$prog" | grep -oE 'ioctl\(fd, 0x4611, [0-9]+\)' >> "$CZ_TEST_CALLS"
exit "${CZ_TEST_PY_RC:-0}"
EOF
# Real `journalctl -b -1 -n 1 -o short-unix` output: FRACTIONAL seconds, then host,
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
hooked() { [ -f "$SPIDEV/spi0.0/reset" ] && [ "$(cat "$SPIDEV/spi0.0/reset" 2>/dev/null)" = "1" ]; }
sys_reset() { rm -rf "$SYS"; mkdir -p "$SYS"; }
mkfb() { mkdir -p "$SYS/$1"; printf '%s' "$2" > "$SYS/$1/virtual_size"; printf '%s' "${3:-0}" > "$SYS/$1/blank"; }
bl_reset() { rm -rf "$BLD"; mkdir -p "$BLD"
             printf '100' > "$BLD/max_brightness"; printf '0' > "$BLD/brightness"; printf '0' > "$BLD/bl_power"; }
# mkspi <devname> <mode>   mode: writable | readonly | isdir | absent
mkspi() {
    rm -rf "$SPIDRV" "$SPIDEV"
    mkdir -p "$SPIDRV/panel-mipi-dbi-spi" "$SPIDEV"
    [ "$2" = absent ] && return 0
    mkdir -p "$SPIDRV/panel-mipi-dbi-spi/$1" "$SPIDEV/$1"
    case "$2" in
        writable) : > "$SPIDEV/$1/reset" ;;
        readonly) printf 'x' > "$SPIDEV/$1/reset"; chmod 444 "$SPIDEV/$1/reset" ;;
        isdir)    mkdir -p "$SPIDEV/$1/reset" ;;   # -w true, but the write fails
    esac
}
# run <prev-stamp> <now-stamp> [threshold] [uptime-secs]
# uptime defaults to 30s: the service runs early in boot, before getty@tty1.
run() {
    : > "$CZ_TEST_CALLS"; bl_reset
    printf '%s.12 1796300000.00\n' "${4:-30}" > "$UPT"
    CZ_TEST_PREV="$1" CZ_TEST_NOW="$2" \
    CZ_PANEL_SYSFS="$SYS" CZ_PANEL_BACKLIGHT="$BLD" \
    CZ_PANEL_SPI_DRIVERS="$SPIDRV" CZ_PANEL_SPI_DEVICES="$SPIDEV" \
    CZ_PANEL_JOURNALCTL="$MOCK/journalctl" CZ_PANEL_DATE="$MOCK/zeddate" \
    CZ_PANEL_UPTIME_FILE="$UPT" \
    CZ_PANEL_COLD_SECONDS="${3:-600}" CZ_PANEL_BLANK_SETTLE=0.4 \
    bash "$SCRIPT" 2>&1
}

NOW=1764000000
sys_reset; mkfb fb0 '320,170'; mkspi spi0.0 writable

echo "=== off long enough -> re-init via the driver hook, WITHOUT blanking ==="
out=$(run $((NOW - 3600)) "$NOW")
hooked && ok "wrote 1 to the driver reset hook" || bad "reset hook not written: $out"
cycled && bad "also ran the FBIOBLANK fallback - the panel would still blink" \
       || ok "no FBIOBLANK cycle, so no blanking and no flicker"
case "$out" in *"driver reset hook"*) ok "logs which path it used" ;; *) bad "path not logged: $out" ;; esac
case "$out" in *"past the 600s threshold"*) ok "logs the decision and the measured gap" ;;
    *) bad "decision not logged: $out" ;; esac
case "$out" in *"off for 3570s"*) ok "gap is exact: (now - uptime) - prev = 3570s" ;;
    *) bad "gap arithmetic wrong: $out" ;; esac
[ "$(cat "$BLD/brightness")" = "100" ] && ok "brightness re-asserted to max afterwards" \
    || bad "brightness left at $(cat "$BLD/brightness")"
case "$out" in *"post-state:"*) ok "logs the post-state for the next diagnosis" ;;
    *) bad "no post-state logged: $out" ;; esac

echo "=== the hook is resolved through the driver, not a hardcoded spi0.0 ==="
mkspi spi0.1 writable
out=$(run $((NOW - 3600)) "$NOW")
[ "$(cat "$SPIDEV/spi0.1/reset" 2>/dev/null)" = "1" ] && ok "uses the bound device spi0.1" \
    || bad "did not follow the driver's bound device: $out"
mkspi spi0.0 writable

echo "=== no hook -> fall back to the FBIOBLANK cycle ==="
mkspi spi0.0 absent
out=$(run $((NOW - 3600)) "$NOW")
cycled && ok "falls back to FBIOBLANK when the driver has no reset hook" || bad "no fallback: $out"
seq=$(calls | grep -oE '0x4611, [04]' | tr '\n' ' ')
[ "$seq" = "0x4611, 4 0x4611, 0 " ] && ok "fallback ioctl order is powerdown(4) then unblank(0)" \
    || bad "fallback ioctl sequence wrong: [$seq]"
case "$out" in *"cycled /dev/fb0"*) ok "logs the fallback path" ;; *) bad "fallback not logged: $out" ;; esac

echo "=== an unwritable or failing hook also falls back ==="
mkspi spi0.0 readonly
out=$(run $((NOW - 3600)) "$NOW")
cycled && ok "read-only hook -> FBIOBLANK fallback" || bad "read-only hook did not fall back: $out"
mkspi spi0.0 isdir
out=$(run $((NOW - 3600)) "$NOW")
cycled && ok "hook whose write fails -> FBIOBLANK fallback" || bad "failed hook write did not fall back: $out"
case "$out" in *"rejected the write"*) ok "says the hook write was rejected" ;; *) bad "rejection not logged: $out" ;; esac
mkspi spi0.0 writable

echo "=== the fractional timestamp is parsed (regression) ==="
out=$(run $((NOW - 100)) "$NOW" 600 30)
# gap = (now - uptime) - prev = (NOW-30) - (NOW-100) = 70
case "$out" in *"off for 70s"*) ok "fractional stamp parsed: gap = 70s" ;;
    *) bad "fractional stamp not parsed - the gap was not computed: $out" ;; esac
hooked && bad "acted after only 70s off - the fractional stamp was rejected" \
       || ok "correctly skips a 70s power-off"

echo "=== the gap is boot-relative, not wall-clock (regression) ==="
# Same 30s power-off, but the script runs two hours into the current boot. Off a
# wall clock this reads as a 7230s gap and acts; from boot start it is still 30s.
out=$(run $((NOW - 7230)) "$NOW" 600 7200)
case "$out" in *"off for 30s"*) ok "boot-relative gap is 30s even 2h into the boot" ;;
    *) bad "gap is not boot-relative: $out" ;; esac
hooked && bad "used the wall clock - a long-running boot always looks cold" \
       || ok "does not act when the boot is old but the power-off was short"

echo "=== off only briefly -> leave the panel alone ==="
out=$(run $((NOW - 60)) "$NOW" 600 0)
hooked && bad "wrote the reset hook after only 60s off" || ok "no hook write after a 60s power-off"
cycled && bad "cycled after only 60s off" || ok "no FBIOBLANK cycle either"
case "$out" in *"within the 600s threshold"*) ok "logs that it skipped, and why" ;;
    *) bad "skip not logged: $out" ;; esac

echo "=== the threshold boundary is inclusive, and configurable ==="
out=$(run $((NOW - 600)) "$NOW" 600 0); hooked && bad "acted at exactly the threshold" || ok "gap == threshold skips (<=)"
out=$(run $((NOW - 601)) "$NOW" 600 0); hooked || bad "did not act one second past the threshold"
hooked && ok "gap == threshold+1 acts"
out=$(run $((NOW - 120)) "$NOW" 60 0)
hooked && ok "a 60s threshold makes a 120s gap cold" || bad "CZ_PANEL_COLD_SECONDS ignored"

echo "=== bias toward acting when the gap cannot be trusted ==="
out=$(run "" "$NOW")
hooked && ok "acts when there is no previous boot (fresh flash)" || bad "skipped with no previous boot: $out"
case "$out" in *"no previous boot readable"*) ok "says why" ;; *) bad "reason not logged: $out" ;; esac
out=$(run $((NOW + 5000)) "$NOW")
hooked && ok "acts on a negative gap (clock moved backwards)" || bad "skipped on an implausible gap: $out"
case "$out" in *"implausible"*) ok "says why" ;; *) bad "implausible gap not logged: $out" ;; esac
# No readable uptime: invoked directly, since run() always writes a valid one.
: > "$CZ_TEST_CALLS"; bl_reset
out=$(CZ_TEST_PREV=$((NOW - 3600)) CZ_TEST_NOW="$NOW" \
      CZ_PANEL_SYSFS="$SYS" CZ_PANEL_BACKLIGHT="$BLD" \
      CZ_PANEL_SPI_DRIVERS="$SPIDRV" CZ_PANEL_SPI_DEVICES="$SPIDEV" \
      CZ_PANEL_JOURNALCTL="$MOCK/journalctl" CZ_PANEL_DATE="$MOCK/zeddate" \
      CZ_PANEL_UPTIME_FILE="$WORK/nonexistent" bash "$SCRIPT" 2>&1)
hooked && ok "acts when /proc/uptime cannot be read" || bad "skipped with no readable uptime: $out"

echo "=== the fallback resolves the panel by size, never by index ==="
# The fb index is not stable across boots - confirmed swapped on 2026-12-05.
mkspi spi0.0 absent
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
cycled && bad "cycled a framebuffer that is not the panel" || ok "fallback does nothing when no panel fb exists"
case "$out" in *"no 320x170 panel framebuffer"*) ok "says why" ;; *) bad "reason not logged: $out" ;; esac
sys_reset; mkfb fb0 '320,170'; mkspi spi0.0 writable

echo "=== a failed fallback ioctl is reported, not swallowed ==="
mkspi spi0.0 absent
# Exported, not prefixed: VAR=x before a function call does not reliably reach the
# mock that the function's child spawns.
export CZ_TEST_PY_RC=1
out=$(run $((NOW - 3600)) "$NOW"); rc=$?
unset CZ_TEST_PY_RC
[ "$rc" = 1 ] && ok "exits non-zero so systemd records the failure" || bad "exit was $rc, expected 1"
case "$out" in *"FBIOBLANK cycle"*"failed"*) ok "logs that the cycle failed" ;;
    *) bad "failure not logged: $out" ;; esac
mkspi spi0.0 writable

echo "=== the unit is ordered so any fallback blink lands on an empty console ==="
grep -q '^Type=oneshot$' "$UNIT" && ok "Type=oneshot" || bad "not a oneshot service"
grep -q '^ExecStart=/usr/lib/cardputerzero/panel-reinit$' "$UNIT" \
    && ok "ExecStart matches the install path" || bad "ExecStart does not match the install path"
for u in lcd-console.service cz-splash.service; do
    grep -q "^After=.*$u" "$UNIT" && ok "ordered after $u (panel fb exists, console mapped)" \
        || bad "not ordered after $u"
done
grep -q '^Before=getty@tty1.service$' "$UNIT" \
    && ok "ordered before getty@tty1, so the banner is drawn after the panel is known good" \
    || bad "not ordered before getty@tty1"
grep -q '^StandardOutput=journal$' "$UNIT" \
    && ok "output goes to the journal (the original defect was invisible)" \
    || bad "output is not journalled"
grep -q '^TimeoutStartSec=' "$UNIT" \
    && ok "bounded by TimeoutStartSec, so it cannot hold the login prompt" \
    || bad "no TimeoutStartSec"
grep -q '^DefaultDependencies=no$' "$UNIT" \
    && bad "DefaultDependencies=no would drop the sysinit ordering this unit relies on" \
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
