#!/bin/bash
# Layout test for cz-menu-theme: render main + a submenu, strip ANSI, and verify
# every line is exactly 53 columns and each screen fits the console row budget.
# Run: bash tests/cz-menu-theme-layout.sh
set -u
export LC_ALL=C.UTF-8
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../stage2/06-cpz-features/files/cz-menu-theme"
# cz-menu-theme sources the shared theme lib from /usr/local/lib, which does not
# exist on a dev machine, so point it at the copy in the source tree.
export CZ_THEME="$HERE/../stage2/06-cpz-features/files/cz-theme.sh"
export CZ_SIGNAL="$HERE/../stage2/06-cpz-features/files/cz-signal.sh"
export CZ_STANDBY="$HERE/../stage2/06-cpz-features/files/cz-standby.sh"
[ -r "$CZ_THEME" ] || { echo "missing $CZ_THEME"; exit 1; }
[ -r "$CZ_SIGNAL" ] || { echo "missing $CZ_SIGNAL"; exit 1; }
[ -r "$CZ_STANDBY" ] || { echo "missing $CZ_STANDBY"; exit 1; }
# Pin the standby config to a path that does not exist, so the idle timeout is
# the 5-minute default whatever happens to be in the developer's own $HOME.
export CZ_STANDBY_CONF="$HERE/../.cz-standby.conf.does-not-exist"
FUNCS="$(mktemp)"
WIRELESS="$(mktemp)"
WIRELESS_NONE="$(mktemp)"
trap 'rm -f "$FUNCS" "$WIRELESS" "$WIRELESS_NONE"' EXIT
# The header bars are read from /proc/net/wireless, which on a dev machine
# reports the host's own WiFi, so pin the source: -48 dBm is 4 bars, and a file
# with only its two header lines means "no interface is associated".
# cz-signal-bars.sh covers the rest of the mapping.
printf '%s\n' \
  'Inter-| sta-|   Quality        |   Discarded packets               | Missed | WE' \
  ' face | tus | link level noise |  nwid  crypt   frag  retry   misc | beacon | 22' \
  ' wlan1: 0000   62.  -48.  -256        0      0      0      0      7        0' > "$WIRELESS"
head -2 "$WIRELESS" > "$WIRELESS_NONE"
export CZ_WIRELESS="$WIRELESS"
# Load only the function/theme definitions, not the interactive main loop.
n=$(grep -n '^while :; do' "$SRC" | tail -1 | cut -d: -f1)
head -n $((n-1)) "$SRC" > "$FUNCS"
source "$FUNCS"
# Mock environment-dependent helpers so the test runs anywhere.
clear() { :; }
bat() { printf '%s' '85%'; }
bl()  { printf '%s' '60'; }
blm() { printf '%s' '100'; }
vol() { printf '%s' '40%'; }
temp() { printf '%s' '45.0°C'; }

# Render the real screens from cz-menu-theme rather than a hand-copied mirror, so
# this test cannot silently drift from the menu it is supposed to be checking.
# menu() draws the whole screen before reading a key, so feeding it the Back key
# makes it render exactly once and return without executing any menu command.
# Repeated so a stray earlier read cannot leave us looping on EOF.
Z='0000000000'
render_main()    { main_screen; }
render_sub()     { printf '%s' "$Z" | m_audio; }
render_system()  { printf '%s' "$Z" | m_system; }
render_display() { printf '%s' "$Z" | m_display; }
render_network() { printf '%s' "$Z" | m_network; }
render_eth()     { printf '%s' "$Z" | m_eth; }
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
check() {
    local label="$1" body="$2" bad=0 w l rows
    echo "----- $label -----"
    printf '%s\n' "$body"
    while IFS= read -r l; do
        w=${#l}; [ "$w" -ne 53 ] && { echo "  !! width $w (want 53): [$l]"; bad=1; }
    done <<< "$body"
    rows=$(printf '%s\n' "$body" | wc -l)
    # A render that silently produced too little would still satisfy the width
    # loop and the row budget, so require a plausible minimum as well.
    [ "$rows" -lt 6 ] && { echo "  !! only $rows rows - render looks empty/truncated"; bad=1; }
    echo "  rows=$rows (console=14, tmux~13)  widths_ok=$([ $bad = 0 ] && echo yes || echo NO)"
    [ "$bad" = 0 ] && [ "$rows" -le 13 ]
}
render_ask() { printf 'n' | ask "Reboot the device?"; }
main_s="$(render_main | strip)"; sub_s="$(render_sub | strip)"; sys_s="$(render_system | strip)"; disp_s="$(render_display | strip)"
net_s="$(render_network | strip)"; eth_s="$(render_eth | strip)"
check "MAIN" "$main_s"; a=$?
check "AUDIO submenu" "$sub_s"; b=$?
check "SYSTEM submenu" "$sys_s"; s=$?
check "DISPLAY submenu" "$disp_s"; d=$?
# The Eth submenu is the one that overflowed: nine entries rendered 15 rows on a
# 14-row panel. Rendering it here is what keeps it at seven.
check "NETWORK submenu" "$net_s"; n=$?
check "ETH submenu" "$eth_s"; e=$?
check "CONFIRM(ask)" "$(render_ask | strip)"; c=$?
# Status bar fields per context.
st=0
case "$main_s" in *"Battery:"*"Date:"*"Time:"*) ;; *) st=1 ;; esac
case "$sub_s" in *"Vol:"*) ;; *) st=1 ;; esac
case "$sys_s" in *"BL:"*"Temp:"*) ;; *) st=1 ;; esac
case "$disp_s" in *"BL:"*) ;; *) st=1 ;; esac
[[ "$main_s" =~ Time:\ [0-9][0-9]:[0-9][0-9](am|pm) ]] || { st=1; echo "  !! main Time not in am/pm"; }
echo "status fields (main=Battery/Date/Time, audio=Vol, system=BL/Temp, display=BL): $([ $st = 0 ] && echo OK || echo FAIL)"
# Header signal bars: title flush left, bars flush right in a fixed 4-column
# field, and the title in the same column whether or not wifi is up, so the
# heading cannot shift sideways when the radio connects or drops.
sig=0
title_col() { printf '%s' "${1%%CARDPUTER ZERO*}"; }
tl=$(printf '%s\n' "$main_s" | sed -n 2p)
case "$tl" in '║ CARDPUTER ZERO '*) ;; *) sig=1; echo "  !! title not flush left: [$tl]" ;; esac
case "$tl" in *'|||| ║') ;; *) sig=1; echo "  !! bars not flush right: [$tl]" ;; esac
# hdr_lite has no status line but shares the same title row.
tl_lite=$(hdr_lite "RECORDINGS" | strip | sed -n 2p)
case "$tl_lite" in '║ RECORDINGS '*'|||| ║') ;; *) sig=1; echo "  !! hdr_lite title row wrong: [$tl_lite]" ;; esac
# No associated interface: the field goes blank, the title stays put.
CZ_WIRELESS="$WIRELESS_NONE"
tl_none=$(render_main | strip | sed -n 2p)
CZ_WIRELESS="$WIRELESS"
case "$tl_none" in *'|'*) sig=1; echo "  !! bars shown with no wifi: [$tl_none]" ;; esac
[ "$(title_col "$tl")" = "$(title_col "$tl_none")" ] \
    || { sig=1; echo "  !! title moved when wifi dropped"; }
[ "${#tl_none}" -eq 53 ] || { sig=1; echo "  !! no-wifi title row is ${#tl_none} wide, want 53"; }
# CONFIRM is a modal question, not a menu page: still centred, still no bars.
tl_ask=$(render_ask | strip | sed -n 2p)
case "$tl_ask" in *'|'*) sig=1; echo "  !! CONFIRM dialog grew bars: [$tl_ask]" ;; esac
case "$tl_ask" in '║ CONFIRM'*) sig=1; echo "  !! CONFIRM title lost its centring: [$tl_ask]" ;; esac
echo "header signal bars (left title, right 4-col field, stable with no wifi): $([ $sig = 0 ] && echo OK || echo FAIL)"
# Every key the main screen advertises must have a matching case branch in the
# real script, and every case branch must be advertised. This is what catches a
# menu edit that updated the labels but forgot the dispatch, or the reverse.
bind=0
rendered=$(printf '%s\n' "$main_s" | grep -v 'Battery:' \
    | grep -oE '[0-9] [A-Z][A-Za-z]*' | awk '{print $1}' | sort -u)
dispatched=$(grep -oE '^      [0-9]\)' "$SRC" | grep -oE '[0-9]' | sort -u)
# NB: do not reuse a/b/s/d/c here -- those hold the check() results.
for key in $rendered; do
    printf '%s\n' "$dispatched" | grep -qx "$key" \
        || { echo "  !! main screen shows key $key but no case branch handles it"; bind=1; }
done
for key in $dispatched; do
    printf '%s\n' "$rendered" | grep -qx "$key" \
        || { echo "  !! case branch $key is not shown on the main screen"; bind=1; }
done
echo "main screen keys match the case dispatch: $([ $bind = 0 ] && echo OK || echo FAIL)"
echo "  rendered=[$(echo $rendered | tr -s ' ')] dispatched=[$(echo $dispatched | tr -s ' ')]"
# The set comparison above cannot catch a half-swap: moving a label to another
# key without moving its action leaves both digit sets identical while the menu
# lies about what each key does. Verified blind - reverting only key 4's action
# after the WiFi/Recorder swap still reported LAYOUT OK. So pair each rendered
# label with a marker that must appear in the command its key dispatches.
declare -A EXPECT=( [Camera]=cz-camera [Music]=cmus [News]=cz-news
                    [Recorder]=cz-record [IR]=m_ir [System]=m_system
                    [CLI]=tmux [Network]=m_network [Files]=cz-files [Logout]=do_logout )
CASELINES=$(grep -E '^      [0-9]\)' "$SRC" | sed 's/^      //')
pair=0
while read -r key label; do
    [ -n "$key" ] || continue
    if [ -z "${EXPECT[$label]:-}" ]; then
        echo "  !! no expectation recorded for label '$label' on key $key"; pair=1; continue
    fi
    cmd=$(printf '%s\n' "$CASELINES" | awk -v k="$key" 'BEGIN{FS=") "} $1==k {print $2}')
    case "$cmd" in
      *"${EXPECT[$label]}"*) ;;
      *) echo "  !! key $key shows '$label' but dispatches: ${cmd:-<nothing>}"; pair=1 ;;
    esac
done < <(printf '%s\n' "$main_s" | grep -v 'Battery:' | grep -oE '[0-9] [A-Z][A-Za-z]*' | sort -u)
echo "each key's label matches the action it dispatches: $([ $pair = 0 ] && echo OK || echo FAIL)"
# ask must confirm only on y/Y; anything else (incl. Enter) is No.
printf 'y'  | ask "Q?" >/dev/null; r1=$?
printf 'Y'  | ask "Q?" >/dev/null; r2=$?
printf 'n'  | ask "Q?" >/dev/null; r3=$?
printf '\n' | ask "Q?" >/dev/null; r4=$?
beh=0; [ "$r1" = 0 ] && [ "$r2" = 0 ] && [ "$r3" = 1 ] && [ "$r4" = 1 ] || beh=1
echo "ask accepts y/Y only (y=$r1 Y=$r2 n=$r3 enter=$r4): $([ $beh = 0 ] && echo OK || echo FAIL)"
# All ten digit keys are taken, so DJI 4G gets `d`. It has no item row of its
# own (the hint line advertises it), which keeps the main screen at 12 rows.
# Require both sides of the contract plus the marker dj4ghub's installer looks
# for: without it, that installer would add a second d|D) branch.
dj=0
case "$main_s" in *"d for DJI 4G"*) ;; *) dj=1; echo "  !! main hint does not advertise d for DJI 4G";; esac
grep -qE '^      d\|D\) need dji4ghub && dji4ghub compact' "$SRC" \
    || { dj=1; echo "  !! main loop has no d|D) branch running dji4ghub compact"; }
grep -q 'DJI4GHUB_LAUNCHER' "$SRC" \
    || { dj=1; echo "  !! launcher lacks the DJI4GHUB_LAUNCHER marker"; }
echo "DJI 4G key advertised in the hint and dispatched: $([ $dj = 0 ] && echo OK || echo FAIL)"
# SSH and Calculator live in submenus (Network / System), so the main screen
# is untouched. Pin both entries and their dispatch in BOTH menus: the plain
# fallback must stay in step with the themed default.
sc=0
case "$net_s" in *"SSH"*) ;; *) sc=1; echo "  !! NETWORK submenu lost the SSH entry";; esac
case "$sys_s" in *"Calculator"*) ;; *) sc=1; echo "  !! SYSTEM submenu lost the Calculator entry";; esac
for m in "$SRC" "$HERE/../stage2/06-cpz-features/files/cz-menu"; do
    grep -q "\"SSH\"[[:space:]]*'cz-ssh'" "$m" \
        || { sc=1; echo "  !! $(basename "$m"): SSH entry does not dispatch cz-ssh"; }
    grep -q "\"Calculator\"[[:space:]]*'cz-calc'" "$m" \
        || { sc=1; echo "  !! $(basename "$m"): Calculator entry does not dispatch cz-calc"; }
done
echo "SSH/Calculator entries present and dispatched in both menus: $([ $sc = 0 ] && echo OK || echo FAIL)"
echo
if [ "$a" = 0 ] && [ "$b" = 0 ] && [ "$s" = 0 ] && [ "$d" = 0 ] && [ "$c" = 0 ] && [ "$n" = 0 ] && [ "$e" = 0 ] && [ "$beh" = 0 ] && [ "$st" = 0 ] && [ "$bind" = 0 ] && [ "$sig" = 0 ] && [ "$pair" = 0 ] && [ "$dj" = 0 ] && [ "$sc" = 0 ]; then echo "LAYOUT OK"; else echo "LAYOUT PROBLEM"; exit 1; fi
