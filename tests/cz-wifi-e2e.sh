#!/bin/bash
# End-to-end test for cz-wifi SSID escape parsing (scan / signal / join).
# nmcli -t escapes ':' as '\:' and '\' as '\\'; this verifies cz-wifi
# decodes them and passes the real SSID to nmcli connection add.
# Run: bash tests/cz-wifi-e2e.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CZ="$HERE/../stage2/06-cpz-features/files/cz-wifi"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
MOCK="$WORK/bin"
mkdir -p "$MOCK"
export CZ_TEST_CALLS="$WORK/nmcli-calls.log"
: > "$CZ_TEST_CALLS"

# Bars come from /proc/net/wireless via cz-signal.sh, so pin both: without this
# the assertion would read the build host's own WiFi. -59 dBm agrees with the
# 82% nmcli reports below (nmcli SIGNAL% is roughly 2*(dBm+100)).
cat > "$WORK/wireless" <<'EOF'
Inter-| sta-|   Quality        |   Discarded packets               | Missed | WE
 face | tus | link level noise |  nwid  crypt   frag  retry   misc | beacon | 22
 wlan0: 0000   51.  -59.  -256        0      0      0      0      6        0
EOF
export CZ_WIRELESS="$WORK/wireless"
export CZ_SIGNAL="$HERE/../stage2/06-cpz-features/files/cz-signal.sh"

cat > "$MOCK/nmcli" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$CZ_TEST_CALLS"
case "$*" in
  "-t -f DEVICE,TYPE device")
    echo "wlan0:wifi"; echo "eth0:ethernet" ;;
  "-t -f SSID,SIGNAL,SECURITY device wifi list ifname wlan0")
    printf '%s\n' \
      'Cafe\:Guest:82:WPA1 WPA2' \
      'back\\slash:70:WPA2' \
      'mix\\\:colon:60:WPA2' \
      'HomeWiFi:55:WPA2' \
      'OpenNet:40:' \
      ':30:WPA2' \
      'SaeNet:50:WPA3' ;;
  "-t -f ACTIVE,SSID,SIGNAL,RATE,CHAN device wifi list ifname wlan0")
    printf '%s\n' \
      'no:HomeWiFi:55:135 Mbit/s:1' \
      'yes:Cafe\:Guest:82:270 Mbit/s:6' ;;
  "connection up "*)
    # Fail the first N activations. Counted from the call log, which this mock
    # appends to BEFORE the case runs, so the current call is already included
    # and N=2 means "this one and the next".
    ups=$(grep -c '^connection up ' "$CZ_TEST_CALLS" 2>/dev/null)
    if [ -n "${CZ_TEST_UP_FAILS:-}" ] && [ "$ups" -le "$CZ_TEST_UP_FAILS" ]; then
      # NM's real text for a rejected passphrase: it re-enters need-auth, finds
      # no agent, and fails with reason 7. Captured from the device journal
      # 2026-12-25, with the SSID and BSSID replaced.
      echo "Error: Connection activation failed: (7) Secrets were required, but not provided." >&2
      exit 4
    fi
    if [ -n "${CZ_TEST_UP_OTHER_FAIL:-}" ] && [ "$ups" -le "$CZ_TEST_UP_OTHER_FAIL" ]; then
      echo "Error: Connection activation failed: (28) The connection attempt timed out." >&2
      exit 4
    fi
    # nmcli's real success text. Captured and replaced by cz-wifi's own one-liner,
    # because this wraps badly on the 53-column panel.
    echo "Connection successfully activated (D-Bus active path: /org/freedesktop/NetworkManager/ActiveConnection/12)"
    exit 0 ;;
  *) exit 0 ;;
esac
EOF
cat > "$MOCK/ip" <<'EOF'
#!/bin/bash
# cz-wifi calls `ip -brief addr show` for signal() and `ip -4 -brief addr show`
# for the success line after a join; both get the same shape here.
[ -n "${CZ_TEST_NO_ADDR:-}" ] && exit 0
echo "wlan0            UP             192.168.1.42/24"
EOF
chmod +x "$MOCK/nmcli" "$MOCK/ip"
export PATH="$MOCK:$PATH"

fail=0
ok()   { printf 'PASS: %s\n' "$1"; }
bad()  { printf 'FAIL: %s\n' "$1"; fail=1; }
has()  { case "$1" in *"$2"*) ok "$3";; *) bad "$3 — missing [$2] in: $1";; esac; }
hasnt(){ case "$1" in *"$2"*) bad "$3 — unexpected [$2] in: $1";; *) ok "$3";; esac; }
eq()   { if [ "$2" = "$3" ]; then ok "$1"; else printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"; fail=1; fi; }

echo "=== cz-wifi signal ==="
out=$(bash "$CZ" signal); echo "$out"
eq "signal decodes escaped-colon SSID" "SSID   Cafe:Guest" "$(echo "$out" | sed -n 1p)"
eq "signal not shifted (signal)" "Signal 82%" "$(echo "$out" | sed -n 2p)"
eq "signal not shifted (rate)"   "Rate   270 Mbit/s" "$(echo "$out" | sed -n 3p)"
eq "signal not shifted (chan)"   "Chan   6" "$(echo "$out" | sed -n 4p)"
eq "signal bars use the shared 4-bar scale" "Bars   |||." "$(echo "$out" | sed -n 5p)"

echo "=== cz-wifi scan (pick 1 = Cafe:Guest) ==="
out=$(printf '1\nsecretpw\n' | bash "$CZ" scan wlan0); echo "$out"
has  "$out" "Cafe:Guest"  "scan shows decoded colon SSID"
hasnt "$out" 'Cafe\:Guest' "scan has no leftover escape"
has  "$out" "82% WPA1 WPA2" "scan signal/security aligned"
has  "$out" 'back\slash'  "scan decodes double backslash"
hasnt "$out" 'back\\slash' "scan has no doubled backslash"
has  "$out" 'mix\:colon'  "scan decodes mixed backslash+colon"
has  "$out" "HomeWiFi"    "scan skips empty SSID, keeps HomeWiFi"
eq "join got decoded SSID" \
  "connection add type wifi con-name Cafe:Guest ifname wlan0 ssid Cafe:Guest wifi.hidden no wifi-sec.key-mgmt wpa-psk wifi-sec.psk secretpw" \
  "$(grep 'connection add' "$CZ_TEST_CALLS")"

echo "=== cz-wifi scan (pick 2 = back\\slash) ==="
: > "$CZ_TEST_CALLS"
out=$(printf '2\npw2\n' | bash "$CZ" scan wlan0)
eq "join got backslash SSID decoded" \
  'connection add type wifi con-name back\slash ifname wlan0 ssid back\slash wifi.hidden no wifi-sec.key-mgmt wpa-psk wifi-sec.psk pw2' \
  "$(grep 'connection add' "$CZ_TEST_CALLS")"

echo "=== cz-wifi scan (pick 5 = open network) ==="
: > "$CZ_TEST_CALLS"
out=$(printf '5\n' | bash "$CZ" scan wlan0)
eq "open network join without psk" \
  "connection add type wifi con-name OpenNet ifname wlan0 ssid OpenNet wifi.hidden no" \
  "$(grep 'connection add' "$CZ_TEST_CALLS")"

echo "=== a rejected passphrase is retried, not a dead end ==="
# The bug this covers: on the device 2026-12-25 a wrong password produced
# "4-Way Handshake failed ... reason=WRONG_KEY" in wpa_supplicant, NM went to
# need-auth and then failed with "no secrets: No agents were available", and
# cz-wifi printed "could not join <ssid>" and stopped. The user had to leave the
# menu and start again.
: > "$CZ_TEST_CALLS"
out=$(printf '1\nbad1\nbad2\ngood\n' | CZ_TEST_UP_FAILS=2 CZ_WIFI_KEY_WAIT=0 bash "$CZ" scan wlan0); rc=$?
echo "$out"
eq "joins on the third attempt" "0" "$rc"
has "$out" "wrong password" "the user is told the password was rejected"
has "$out" "try 2 of 3" "the retry prompt says which attempt it is on"
eq "three profiles were created" "3" "$(grep -c '^connection add' "$CZ_TEST_CALLS")"
eq "three activations were attempted" "3" "$(grep -c '^connection up ' "$CZ_TEST_CALLS")"
eq "the retried password reached nmcli" "wifi-sec.psk good" \
  "$(grep '^connection add' "$CZ_TEST_CALLS" | tail -1 | grep -o 'wifi-sec.psk .*')"

echo "=== it gives up at the cap instead of looping forever ==="
: > "$CZ_TEST_CALLS"
out=$(printf '1\nb1\nb2\nb3\n' | CZ_TEST_UP_FAILS=9 CZ_WIFI_KEY_WAIT=0 CZ_WIFI_MAX_TRIES=3 \
      bash "$CZ" scan wlan0); rc=$?
[ "$rc" != 0 ] && ok "still exits non-zero when every attempt is rejected" \
              || bad "reported success after three rejected passwords"
has "$out" "giving up after 3 tries" "it says it gave up, and after how many"
hasnt "$out" "connected to" "a rejected password is never reported as connected"
eq "it stops at the cap" "3" "$(grep -c '^connection up ' "$CZ_TEST_CALLS")"

echo "=== a failure that is not a rejected key is NOT retried ==="
# Retrying a timeout or an rfkill problem just repeats the same failure three
# times and hides nmcli's own diagnosis, which is the most specific text there is.
: > "$CZ_TEST_CALLS"
out=$(printf '1\npw\n' | CZ_TEST_UP_OTHER_FAIL=1 CZ_WIFI_KEY_WAIT=0 bash "$CZ" scan wlan0); rc=$?
[ "$rc" != 0 ] && ok "a non-key failure still fails" || bad "a non-key failure was swallowed"
has "$out" "activation failed" "nmcli's own text reaches the user"
hasnt "$out" "wrong password" "it is not misreported as a rejected password"
eq "exactly one activation attempt" "1" "$(grep -c '^connection up ' "$CZ_TEST_CALLS")"

echo "=== WPA3 counts both key-mgmt candidates as one rejection ==="
# cands is "sae wpa-psk", so a wrong key fails twice per password. That must
# still classify as ONE wrong password, or the user is blamed for both.
: > "$CZ_TEST_CALLS"
out=$(printf '6\nbad\ngood\n' | CZ_TEST_UP_FAILS=2 CZ_WIFI_KEY_WAIT=0 bash "$CZ" scan wlan0); rc=$?
eq "joins after one retry" "0" "$rc"
eq "sae is tried first for WPA3" "wifi-sec.key-mgmt sae" \
  "$(grep '^connection add' "$CZ_TEST_CALLS" | head -1 | grep -o 'wifi-sec.key-mgmt [a-z-]*')"
# Both candidates must be tried for the REJECTED password - that is what makes it
# count as one wrong key rather than two. On the retry sae succeeds outright, so
# wpa-psk is not attempted again; asserting a total count would encode that
# accident instead of the intent.
eq "the rejected password tried sae then wpa-psk" "sae wpa-psk" \
  "$(grep '^connection add' "$CZ_TEST_CALLS" | head -2 \
     | grep -o 'key-mgmt [a-z-]*' | awk '{printf "%s%s", (NR>1?" ":""), $2}')"
eq "three profiles: two rejected candidates plus the successful sae" "3" \
  "$(grep -c '^connection add' "$CZ_TEST_CALLS")"
eq "three activations: two rejected candidates plus one success" "3" \
  "$(grep -c '^connection up ' "$CZ_TEST_CALLS")"
has "$out" "wrong password" "one retry message, not two"
eq "the user is prompted exactly twice" "1" "$(printf '%s\n' "$out" | grep -c '^password')"

echo "=== a successful join says so ==="
# Capturing nmcli's output in order to classify failures also swallowed its
# success text, which left the menu's "press any key" as the only feedback
# (reported on the device 2026-12-25). cz-wifi now prints its own line.
: > "$CZ_TEST_CALLS"
out=$(printf '1\nsecretpw\n' | CZ_WIFI_KEY_WAIT=0 bash "$CZ" scan wlan0); rc=$?
eq "join succeeded" "0" "$rc"
has "$out" "connected to Cafe:Guest (192.168.1.42/24)" \
    "the user is told it connected, and gets the address"
hasnt "$out" "D-Bus active path" \
    "nmcli's verbose confirmation is replaced, not dumped on a 53-column panel"

echo "=== the success line still comes after a retry ==="
: > "$CZ_TEST_CALLS"
out=$(printf '1\nbad\ngood\n' | CZ_TEST_UP_FAILS=1 CZ_WIFI_KEY_WAIT=0 bash "$CZ" scan wlan0); rc=$?
eq "joined on the second attempt" "0" "$rc"
has "$out" "wrong password" "the rejection is reported first"
has "$out" "connected to Cafe:Guest (192.168.1.42/24)" "then the success"

echo "=== no address yet still confirms the connection ==="
# DHCP has normally finished by the time `nmcli connection up` returns, but the
# message must not depend on it - and must not print empty parentheses.
: > "$CZ_TEST_CALLS"
out=$(printf '1\npw\n' | CZ_TEST_NO_ADDR=1 CZ_WIFI_KEY_WAIT=0 bash "$CZ" scan wlan0); rc=$?
eq "join succeeded with no address available" "0" "$rc"
has "$out" "connected to Cafe:Guest" "it still says connected"
hasnt "$out" "Cafe:Guest ()" "and does not print empty parentheses"

echo "=== Ctrl-D at the password prompt is a clean cancel ==="
# 100 is the menu's "quit cleanly, do not pause" code, the same one scan already
# returns for a cancelled network choice and cz-recon for a clean quit.
: > "$CZ_TEST_CALLS"
out=$(printf '1\n' | CZ_WIFI_KEY_WAIT=0 bash "$CZ" scan wlan0); rc=$?
eq "EOF at the prompt returns 100" "100" "$rc"
eq "no profile was created" "0" "$(grep -c '^connection add' "$CZ_TEST_CALLS")"

echo "=== an open network still does not prompt at all ==="
: > "$CZ_TEST_CALLS"
out=$(printf '5\n' | CZ_WIFI_KEY_WAIT=0 bash "$CZ" scan wlan0); rc=$?
eq "open network joins with no password prompt" "0" "$rc"
hasnt "$out" "password" "no prompt for a network that has no key"

echo
if [ "$fail" = 0 ]; then echo "ALL TESTS PASSED"; else echo "SOME TESTS FAILED"; fi
exit "$fail"
