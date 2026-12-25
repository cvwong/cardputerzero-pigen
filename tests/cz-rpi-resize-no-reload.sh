#!/bin/bash
# Test the rpi-resize drop-in that turns its self-disable into `--no-reload`.
#
# raspberrypi-sys-mods ships rpi-resize.service as a oneshot that runs once
# (ConditionFirstBoot=yes) and then runs `systemctl disable %n` to stay off.
# Plain `disable` ends in a systemd manager reload, and a reload suspends the
# entire job queue: 4676 ms on this board, measured from the journal of the
# b514278 first boot, with every other unit waiting behind it.
#
# The fix is a drop-in, not an edit to the distro unit. Two things make it easy
# to get wrong, and both are asserted here:
#
#   1. Type=oneshot accepts MULTIPLE ExecStartPost assignments, so appending
#      without a bare `ExecStartPost=` reset leaves both commands queued and the
#      stock one still reloads. (This is the same trap the getty@tty1 banner
#      drop-in has, where Type=idle permits only one ExecStart and the unit fails
#      to load instead.)
#   2. A drop-in in the wrong directory is silently ignored. The directory must
#      be named exactly rpi-resize.service.d.
#
# The reset semantics were verified empirically on systemd 257 - the version this
# image ships - with a scratch user unit: an empty ExecStartPost= did reset the
# list and left ExecStart alone. That is NOT true of ordering dependencies, where
# an empty After= appends instead of resetting, so this technique does not
# generalise to the network.target gate on getty@tty1.
# Run: bash tests/cz-rpi-resize-no-reload.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
DROPIN="$ROOT/stage2/05-cardputerzero/files/10-cz-no-reload.conf"
INSTALL="$ROOT/stage2/05-cardputerzero/01-run.sh"
TARGET='/etc/systemd/system/rpi-resize.service.d/10-cz-no-reload.conf'

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
for f in "$DROPIN" "$INSTALL"; do
    [ -r "$f" ] || { echo "FAIL: missing $f"; exit 1; }
done

echo "=== the drop-in replaces the stock ExecStartPost, not appends to it ==="
grep -q '^\[Service\]$' "$DROPIN" && ok "it is a [Service] drop-in" \
    || bad "no [Service] header - systemd would ignore every line in it"
reset=$(grep -n '^ExecStartPost=$' "$DROPIN" | head -1 | cut -d: -f1)
value=$(grep -n '^ExecStartPost=/usr/bin/systemctl disable --no-reload %n$' "$DROPIN" | head -1 | cut -d: -f1)
[ -n "$reset" ] && ok "a bare ExecStartPost= reset is present (line $reset)" \
    || bad "no bare ExecStartPost= reset - Type=oneshot would keep the stock command too"
[ -n "$value" ] \
    && ok "the replacement is 'systemctl disable --no-reload %n'" \
    || bad "the replacement line is missing or not exactly 'systemctl disable --no-reload %n'"
if [ -n "$reset" ] && [ -n "$value" ] && [ "$reset" -lt "$value" ]; then
    ok "the reset precedes the new value (line $reset < $value)"
else
    bad "ordering wrong (reset ${reset:-none}, value ${value:-none}) - the reset must come first"
fi
n=$(grep -c '^ExecStartPost=.' "$DROPIN")
[ "$n" = 1 ] && ok "exactly one non-empty ExecStartPost survives" \
    || bad "expected 1 non-empty ExecStartPost, found $n - the stock reload would still run"
# %n is what makes it disable ITSELF. A literal unit name would work today but
# would silently disable the wrong thing if the unit were ever renamed.
grep -qF -- '--no-reload %n' "$DROPIN" \
    && ok "it still uses %n, so the unit disables itself" \
    || bad "%n was replaced by a literal name"

echo "=== the drop-in changes nothing else ==="
grep -q '^ExecStart=' "$DROPIN" \
    && bad "the drop-in touches ExecStart - the stock '/usr/bin/true' must be left alone" \
    || ok "ExecStart is untouched"
grep -qE '^(After|Before|Wants|Requires|ConditionFirstBoot)=' "$DROPIN" \
    && bad "the drop-in changes ordering or conditions - only the disable command was the problem" \
    || ok "no ordering or condition overrides"
grep -q '^Type=' "$DROPIN" && bad "the drop-in changes Type" || ok "Type is untouched"
# Resetting a list is only safe if nothing else was in it that we still need.
# RemainAfterExit keeps the unit "active" after the oneshot exits, which
# first-boot-complete.target ordering relies on.
grep -q '^RemainAfterExit=' "$DROPIN" \
    && bad "the drop-in overrides RemainAfterExit" \
    || ok "RemainAfterExit is left to the stock unit"

echo "=== it is installed where systemd will find it ==="
grep -qF 'install -D -m 0644 files/10-cz-no-reload.conf' "$INSTALL" \
    && ok "01-run.sh installs the drop-in 0644" \
    || bad "no install line for the drop-in"
grep -qF "\${ROOTFS_DIR}${TARGET}" "$INSTALL" \
    && ok "it lands in rpi-resize.service.d/ (a wrong directory is silently ignored)" \
    || bad "the install path is not ${TARGET}"
# The distro unit itself must stay pristine: patching it would be lost on the
# next raspberrypi-sys-mods upgrade and is not how this repo overrides units.
n=$(grep -rl 'usr/lib/systemd/system/rpi-resize.service' \
       "$ROOT"/stage0 "$ROOT"/stage1 "$ROOT"/stage2 "$ROOT"/export-image 2>/dev/null | wc -l)
[ "$n" = 0 ] \
    && ok "no stage edits the stock unit file - the override is a drop-in only" \
    || bad "$n stage file(s) touch the stock rpi-resize.service"

echo "=== the drop-in documents what it replaces ==="
# If raspberrypi-sys-mods ever changes the stock command, the comment is what
# tells the next reader that this drop-in is aimed at a specific argv.
grep -qF 'systemctl disable' "$DROPIN" && grep -qiF 'reload' "$DROPIN" \
    && ok "the file explains the reload it is avoiding" \
    || bad "the drop-in does not say why it exists"
grep -qF 'ExecStartPost' "$DROPIN" && grep -qiF 'oneshot' "$DROPIN" \
    && ok "it records that Type=oneshot is what makes the reset necessary" \
    || bad "it does not explain why the bare reset is load-bearing"

echo
if [ "$fail" = 0 ]; then echo "RPI-RESIZE NO-RELOAD OK"; else echo "RPI-RESIZE NO-RELOAD PROBLEM"; exit 1; fi
