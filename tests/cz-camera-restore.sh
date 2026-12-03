#!/bin/bash
# E2E test for cz-camera's console restore path.
#
# cz-camera switches the VT to KD_GRAPHICS so camera_app can own the panel, and
# camera_app issues FBIOBLANK of its own. Restoring KD_TEXT on exit undoes
# neither, so leaving the camera used to hand back a dark panel: the menu
# repainted into a powered-down framebuffer and the device looked dead until
# something else re-asserted the backlight. This is the same class of bug
# cz-splash-unblank-e2e.sh covers, and it mocks python3 the same way so the
# ioctls are OBSERVED rather than the source merely grepped for a constant.
#
# The panel framebuffer index is not stable across boots, so the resolution of
# WHICH fb to unblank is tested as hard as the unblank itself: picking the wrong
# one unblanks the monitor and leaves the panel dark, which is indistinguishable
# from not unblanking at all.
# Run: bash tests/cz-camera-restore.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CZ="$HERE/../stage2/06-cpz-features/files/cz-camera"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MOCK="$WORK/bin"; mkdir -p "$MOCK"
SYS="$WORK/sys"

export CZ_TEST_CALLS="$WORK/calls.log"

# cz-camera invokes python3 two ways, and the mock has to tell them apart:
#   vtmode  -> `python3 - <vt> <mode>`, program on stdin, last arg is the mode
#   unblank -> `python3 -c '<program>' <device>`, last arg is the device
# The ioctl constant lives in the program text, so scan that - never the args.
cat > "$MOCK/python3" <<'EOF'
#!/bin/bash
if [ "$1" = "-c" ]; then prog="$2"; shift 2; else prog=$(cat); shift; fi
last="${*: -1}"
case "$prog" in
  *0x4611*) printf 'FBIOBLANK %s\n' "$last" >> "$CZ_TEST_CALLS" ;;
  *0x4B3A*) case "$last" in
              graphics) printf 'KDSETMODE graphics\n' >> "$CZ_TEST_CALLS" ;;
              *)        printf 'KDSETMODE text\n'     >> "$CZ_TEST_CALLS" ;;
            esac ;;
esac
exit 0
EOF
printf '#!/bin/sh\necho 1\n'  > "$MOCK/fgconsole"
printf '#!/bin/sh\nexit 0\n'  > "$MOCK/clear"
chmod +x "$MOCK"/*
export PATH="$MOCK:$PATH"

APPSTUB="$WORK/fake-camera_app"
printf '#!/bin/sh\nexit 0\n' > "$APPSTUB"; chmod +x "$APPSTUB"
LINGER="$WORK/lingering-camera_app"
printf '#!/bin/sh\nexec sleep 30\n' > "$LINGER"; chmod +x "$LINGER"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
calls() { cat "$CZ_TEST_CALLS" 2>/dev/null; }
sys_reset() { rm -rf "$SYS"; }
mkfb() { mkdir -p "$SYS/$1"; printf '%s' "$2" > "$SYS/$1/virtual_size"; }
# Clears only the ioctl log. It must NOT touch $SYS: wiping the fake framebuffers
# here would make every case fall through to the /dev/fb0 fallback and pass for
# the wrong reason.
run() {
    : > "$CZ_TEST_CALLS"
    CZ_CAMERA_APP="$APPSTUB" CZ_CAMERA_SYSFS="$SYS" bash "$CZ" 2>&1
}

echo "=== normal exit restores text mode AND unblanks the panel ==="
sys_reset; mkfb fb0 '320,170'
out=$(run)
echo "--- ioctols observed ---"; calls | sed 's/^/  /'
case "$(calls)" in *KDSETMODE\ graphics*) ok "entered KD_GRAPHICS for camera_app" ;;
    *) bad "never entered KD_GRAPHICS - the test is not exercising the graphics path" ;; esac
case "$(calls)" in *KDSETMODE\ text*) ok "restored KD_TEXT on exit" ;;
    *) bad "did not restore KD_TEXT" ;; esac
case "$(calls)" in *FBIOBLANK*) ok "issued FBIOBLANK on exit" ;;
    *) bad "NO FBIOBLANK - the panel stays powered down after leaving the camera" ;; esac
case "$(calls)" in *"FBIOBLANK /dev/fb0"*) ok "unblanked the panel fb" ;;
    *) bad "FBIOBLANK targeted the wrong device: $(calls | grep FBIOBLANK)" ;; esac
kt=$(calls | grep -n 'KDSETMODE text' | cut -d: -f1 | head -1)
fb=$(calls | grep -n 'FBIOBLANK' | cut -d: -f1 | head -1)
if [ -n "$kt" ] && [ -n "$fb" ] && [ "$kt" -lt "$fb" ]; then
    ok "KD_TEXT ($kt) precedes FBIOBLANK ($fb)"
else
    bad "ordering wrong: KD_TEXT=$kt FBIOBLANK=$fb"
fi

echo "=== picks the panel by size, not by index ==="
# The 2026-11-26 regression: HDMI can hold fb0, making the panel fb1. Unblanking
# fb0 there lights the monitor and leaves the panel dark.
sys_reset; mkfb fb0 '1920,1080'; mkfb fb1 '320,170'
run >/dev/null
case "$(calls)" in *"FBIOBLANK /dev/fb1"*) ok "unblanks fb1 when HDMI holds fb0" ;;
    *) bad "did not select the panel fb: $(calls | grep FBIOBLANK)" ;; esac

echo "=== a rotated panel is still recognised ==="
sys_reset; mkfb fb0 '1920,1080'; mkfb fb1 '1920,1080'; mkfb fb2 '170,320'
run >/dev/null
case "$(calls)" in *"FBIOBLANK /dev/fb2"*) ok "unblanks the 170,320 panel on fb2" ;;
    *) bad "did not find the rotated panel: $(calls | grep FBIOBLANK)" ;; esac

echo "=== with no panel present it falls back to the fb camera_app used ==="
sys_reset; mkfb fb0 '1920,1080'
run >/dev/null
case "$(calls)" in *"FBIOBLANK /dev/fb0"*) ok "falls back to /dev/fb0 rather than unblanking nothing" ;;
    *) bad "no fallback when nothing matched: $(calls | grep FBIOBLANK)" ;; esac

echo "=== the trap covers signals, not just a clean exit ==="
grep -qE "^trap '.*' EXIT INT TERM$" "$CZ" \
    && ok "trap is registered for EXIT, INT and TERM" \
    || bad "trap does not cover EXIT INT TERM - Ctrl+C or a kill would leave a dark panel"
sys_reset; mkfb fb0 '320,170'
: > "$CZ_TEST_CALLS"
CZ_CAMERA_APP="$LINGER" CZ_CAMERA_SYSFS="$SYS" bash "$CZ" >/dev/null 2>&1 &
pid=$!
/bin/sleep 0.5
child=$(pgrep -P "$pid" 2>/dev/null | head -1)
if kill -0 "$pid" 2>/dev/null; then ok "cz-camera still running with camera_app in the foreground"
else bad "cz-camera exited before the signal test"; fi
# A terminal Ctrl+C signals the whole foreground group, so signal both: bash
# defers its trap until the foreground child exits.
kill -TERM "$pid" 2>/dev/null
[ -n "$child" ] && kill -TERM "$child" 2>/dev/null
wait "$pid" 2>/dev/null
case "$(calls)" in *FBIOBLANK*) ok "SIGTERM also unblanks (a killed camera cannot leave a dark panel)" ;;
    *) bad "SIGTERM left the panel blanked" ;; esac

echo "=== the guards still short-circuit before touching the panel ==="
rm -rf "$SYS"; mkfb fb0 '320,170'; : > "$CZ_TEST_CALLS"
out=$(TMUX=/tmp/fake,1,0 CZ_CAMERA_APP="$APPSTUB" CZ_CAMERA_SYSFS="$SYS" bash "$CZ" 2>&1); rc=$?
[ "$rc" = 1 ] && ok "inside tmux it refuses with exit 1" || bad "tmux guard exit was $rc"
case "$out" in *"Leave tmux first"*) ok "and says why" ;; *) bad "no tmux guidance: $out" ;; esac
[ -z "$(calls)" ] && ok "and issues no ioctls at all (panel untouched)" \
    || bad "the tmux path touched the VT: $(calls)"
: > "$CZ_TEST_CALLS"
out=$(CZ_CAMERA_APP="$WORK/nonexistent" CZ_CAMERA_SYSFS="$SYS" bash "$CZ" 2>&1); rc=$?
[ "$rc" = 1 ] && ok "missing camera_app exits 1" || bad "missing-app exit was $rc"
case "$out" in *"camera_app not installed"*) ok "and reports it" ;; *) bad "no message: $out" ;; esac
[ -z "$(calls)" ] && ok "and issues no ioctls" || bad "the missing-app path touched the VT: $(calls)"

echo "=== the app still gets the framebuffer and keypad it expects ==="
grep -qF 'export LV_LINUX_FBDEV_DEVICE=/dev/fb0' "$CZ" \
    && ok "LV_LINUX_FBDEV_DEVICE is still exported for camera_app" \
    || bad "camera_app no longer receives LV_LINUX_FBDEV_DEVICE"
grep -qF 'LV_LINUX_KEYBOARD_DEVICE' "$CZ" \
    && ok "the keypad device is still exported when present" \
    || bad "keypad export is gone"

echo
if [ "$fail" = 0 ]; then echo "CZ-CAMERA-RESTORE OK"; else echo "CZ-CAMERA-RESTORE PROBLEM"; exit 1; fi
