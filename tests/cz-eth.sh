#!/bin/bash
# Unit test for cz-eth: the wired-network diagnostic menu entry (key 8 ->
# Network -> Eth Tool), a text-mode subset of LAN Devil (MIT).
#
# Runs the real script against a synthetic sysfs tree (CZ_ETH_SYS) with stubbed
# nmcli/ip/ping/nc/getent/ethtool/lldpcli, so no network or root is needed. The
# stubs deliberately reproduce the exact output shapes that broke during
# on-device testing, because each of those bugs produced plausible-looking but
# wrong output rather than an error:
#
#   - ethtool indents with a TAB, so "^Link detected" never matched and the
#     tab landed inside the printf field, pushing "auto-negotiation" out of
#     alignment. The stub keeps the tabs.
#   - `ip route`'s full line runs to 81 columns on a 53-column panel. Asserted
#     narrow here, not just on the device.
#   - `ip neigh show dev X` omits the "dev X" field, so the MAC is the token
#     after the literal "lladdr", not a fixed column; reading $5 printed the
#     state and no address. The stub emits the dev-less form.
#   - ping's header contains "from <source>", so an unanchored "from [0-9.]+"
#     made every traceroute hop report this device's own address. The stub
#     emits that header.
#   - "all ports closed" is indistinguishable from a broken probe, so the port
#     check has a positive control.
#
# Run: bash tests/cz-eth.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ETH="$HERE/../stage2/06-cpz-features/files/cz-eth"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
# ck <description> <needle> <haystack>
ck() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (wanted '$2', got: $(head -3 <<<"$3" | tr '\n' '|'))" ;; esac; }
ckno() { case "$3" in *"$2"*) bad "$1 (unexpectedly found '$2')" ;; *) ok "$1" ;; esac; }

[ -f "$ETH" ] || { bad "cz-eth not found at $ETH"; exit 1; }

# ------------------------------------------------------------ fake sysfs ----
SYS="$WORK/sys"; NIC="$SYS/class/net/eth0"
mkdir -p "$NIC"
printf '1'              > "$NIC/carrier"
printf '100'            > "$NIC/speed"
printf 'full'           > "$NIC/duplex"
printf '1500'           > "$NIC/mtu"
printf '02:aa:bb:cc:dd:ee' > "$NIC/address"
printf 'up'             > "$NIC/operstate"
printf '1'              > "$NIC/type"
# A second NIC that must never be picked over the wired one.
mkdir -p "$SYS/class/net/wlan0"; printf '3' > "$SYS/class/net/wlan0/type"

# ------------------------------------------------------------------ stubs ---
BIN="$WORK/bin"; mkdir -p "$BIN"

cat > "$BIN/nmcli" <<'EOF'
#!/bin/bash
# -t -f DEVICE,TYPE device  -> interface detection
# -g FIELD device show IF   -> lease fields, one value per line
args="$*"
case "$args" in
    *"-t -f DEVICE,TYPE device"*)
        [ -n "${NM_NO_ETH:-}" ] && { printf 'wlan0:wifi\n'; exit 0; }
        printf 'eth0:ethernet\nwlan0:wifi\n' ;;
    *"IP4.ADDRESS"*) printf '%s\n' "${NM_ADDR-192.168.50.10/24}" ;;
    *"IP4.GATEWAY"*) printf '%s\n' "${NM_GW-192.168.50.1}" ;;
    *"IP4.DNS"*)     printf '%s\n' ${NM_DNS-192.168.50.2 1.1.1.1} ;;
    *"GENERAL.STATE"*) printf '%s\n' "${NM_STATE-100 (connected)}" ;;
    *) echo "stub nmcli: unhandled: $args" >&2; exit 1 ;;
esac
EOF

cat > "$BIN/ip" <<'EOF'
#!/bin/bash
args="$*"
case "$args" in
    *"-4 -o addr show eth0"*)
        [ -n "${IP_NO_ADDR:-}" ] && exit 0
        echo "2: eth0    inet ${IP_ADDR:-192.168.50.10/24} brd 192.168.50.255 scope global dynamic eth0" ;;
    *"-4 -br addr show eth0"*) echo "eth0  UP  ${IP_ADDR:-192.168.50.10/24}" ;;
    *"route show dev eth0 default"*) echo "default via ${IP_GW:-192.168.50.1} proto dhcp src 192.168.50.10 metric 100" ;;
    *"route show dev eth0"*)
        echo "default via ${IP_GW:-192.168.50.1} proto dhcp src 192.168.50.10 metric 100"
        echo "192.168.50.0/24 proto kernel scope link src 192.168.50.10 metric 100" ;;
    *"-4 neigh show dev eth0"*)
        # The dev-less form: the MAC follows the literal "lladdr". A FAILED
        # entry is included so the script has to drop it.
        cat <<'NEIGH'
192.168.50.1 lladdr 02:11:22:33:44:55 REACHABLE
192.168.50.7 lladdr aa:bb:cc:dd:ee:ff STALE
192.168.50.9 lladdr 00:11:22:33:44:55 FAILED
NEIGH
        ;;
    *"neigh show dev eth0"*)
        # The unfiltered form also carries IPv6, with an extra "router" flag
        # that shifts every field. If cz-eth ever drops the -4, this leaks into
        # the output and the assertion below fails.
        cat <<'NEIGH'
192.168.50.1 lladdr 02:11:22:33:44:55 REACHABLE
192.168.50.7 lladdr aa:bb:cc:dd:ee:ff STALE
192.168.50.9 lladdr 00:11:22:33:44:55 FAILED
fe80::11:22ff:fe33:4455 lladdr 02:11:22:33:44:55 router STALE
NEIGH
        ;;
    *) echo "stub ip: unhandled: $args" >&2; exit 1 ;;
esac
EOF

cat > "$BIN/ping" <<'EOF'
#!/bin/bash
# Reproduces iputils' real shape, including the header that carries "from <src>"
# - the line that made an unanchored parse report every hop as this host.
ttl="" tgt=""
for a in "$@"; do case "$a" in -t) ;; esac; done
prev=""
for a in "$@"; do
    case "$prev" in -t) ttl="$a" ;; esac
    prev="$a"
done
for a in "$@"; do case "$a" in -*|*ms) ;; *) tgt="$a" ;; esac; done
echo "PING $tgt ($tgt) from ${SRC_ADDR:-192.168.50.10} eth0: 56(84) bytes of data."
if [ -n "$PING_FAIL" ]; then
    echo "--- $tgt ping statistics ---"
    echo "1 packets transmitted, 0 received, 100% packet loss, time 0ms"
    exit 1
fi
if [ -n "$ttl" ]; then
    # TTL trace mode: hop 1..2 report an intermediate, 3+ reach the target.
    if [ "$ttl" -lt "${TRACE_REACH:-3}" ]; then
        echo "From ${TRACE_HOP:-192.168.50.1} icmp_seq=1 Time to live exceeded"
        exit 1
    fi
    echo "64 bytes from $tgt: icmp_seq=1 ttl=58 time=${TRACE_RTT:-3.48} ms"
else
    echo "64 bytes from $tgt: icmp_seq=1 ttl=64 time=0.71 ms"
fi
echo "--- $tgt ping statistics ---"
echo "1 packets transmitted, 1 received, 0% packet loss, time 0ms"
echo "rtt min/avg/max/mdev = 0.71/0.71/0.71/0.00 ms"
EOF

cat > "$BIN/nc" <<'EOF'
#!/bin/bash
# Open only for the ports in NC_OPEN, so "all closed" cannot pass by accident.
tgt="" port=""
prev=""
for a in "$@"; do
    case "$prev" in -w) ;; esac
    case "$a" in -z|-w*) ;; *) if [ -z "$tgt" ]; then tgt="$a"; else port="$a"; fi ;; esac
    prev="$a"
done
for p in ${NC_OPEN:-}; do [ "$p" = "$port" ] && exit 0; done
exit 1
EOF

cat > "$BIN/getent" <<'EOF'
#!/bin/bash
kind="$1"; name="$2"
case "$kind" in
    ahostsv4)
        for n in ${GETENT_V4_FAIL:-}; do [ "$n" = "$name" ] && exit 2; done
        printf '%s       STREAM %s\n' "${GETENT_V4:-192.168.50.2}" "$name" ;;
    ahostsv6)
        [ -n "${GETENT_V6_OK:-}" ] && { printf '2001:db8::1 STREAM %s\n' "$name"; exit 0; }
        exit 2 ;;
    *) exit 2 ;;
esac
EOF

cat > "$BIN/ethtool" <<'EOF'
#!/bin/bash
# Leading TABs are the point: they are what real ethtool emits.
if [ "$1" = "-i" ]; then
    printf 'driver: r8152\nversion: v1.12.13\nbus-info: usb-3f980000.usb-1.1\nfirmware-version: \n'
else
    printf '\tSpeed: 100Mb/s\n\tDuplex: Full\n\tAuto-negotiation: on\n\tLink detected: yes\n'
fi
EOF

cat > "$BIN/lldpcli" <<'EOF'
#!/bin/bash
[ -n "${LLDP_ABSENT:-}" ] && exit 127
if [ -n "${LLDP_PERM_DENIED:-}" ]; then
    echo "Permission denied on /run/lldpd.socket" >&2; exit 1
fi
if [ -n "${LLDP_EMPTY:-}" ]; then exit 0; fi
# Default fixture reproduces the *shape* of real CDP output captured from a
# managed router on 2026-11-29, with every identifier replaced by a synthetic
# value so the suite does not publish a real network's topology. The shape is
# what matters, and it defeats a positional parser in two ways: the Interface
# line ends in a Time field, and SysDescr wraps onto a second line that itself
# contains colons.
if [ -n "${LLDP_VLAN:-}" ]; then
cat <<'NB'
-------------------------------------------------------------------------------
LLDP neighbors:
-------------------------------------------------------------------------------
Interface:    eth0, via: LLDP, RID: 1, Time: 0 day, 00:01:12
  Chassis:
    ChassisID:    mac 02:11:22:33:44:55
    SysName:      core-switch-01
    SysDescr:     Cisco IOS Software, C2960
    MgmtIP:       192.168.50.254
  Port:
    PortID:       local Gi0/12
    PortDescr:    to-lab-bench
  VLAN:         10, IP allowed
  VLAN:         20, untagged
NB
else
cat <<'NB'
-------------------------------------------------------------------------------
LLDP neighbors:
-------------------------------------------------------------------------------
Interface:    eth0, via: CDPv1, RID: 1, Time: 0 day, 00:07:14
  Chassis:
    ChassisID:    local core-sw-01
    SysName:      core-sw-01
    SysDescr:     ExampleOS running on
                  9.9.9 2020-01-01 00:00:00
    MgmtIP:       10.0.0.254
    Capability:   Router, on
  Port:
    PortID:       ifname Gi0/1
    PortDescr:    Gi0/1
    TTL:          121
-------------------------------------------------------------------------------
NB
fi
EOF

chmod +x "$BIN"/*

export PATH="$BIN:$PATH"
export CZ_ETH_SYS="$SYS"
export CZ_ETH_IFACE=eth0
export CZ_ETH_PATH="$BIN:/usr/bin:/bin"
export CZ_ETH_SWEEP_PARALLEL=32
export CZ_ETH_TRACE_MAXHOPS=4
export SRC_ADDR=192.168.50.10

run() { OUT="$(bash "$ETH" "$@" 2>&1)"; RC=$?; }
# Every line of every screen must fit the 53-column panel.
width_ok() {
    local l w bad=0
    while IFS= read -r l; do
        w=${#l}
        [ "$w" -le 53 ] || { bad=1; echo "    !! $w cols: [$l]"; }
    done <<< "$1"
    return $bad
}

echo "== interface detection =="
run status
ck "detects eth0 (via nmcli, with the sysfs fallback behind it)" "== eth0 ==" "$OUT"

# nmcli reporting no ethernet must fall back to sysfs and still pick the wired
# NIC, not the radio. Asserting "no wired interface" here would be asserting
# that the fallback does not work.
OUT="$(CZ_ETH_IFACE= NM_NO_ETH=1 bash "$ETH" status 2>&1)"
ck "falls back to sysfs when nmcli sees no ethernet" "== eth0 ==" "$OUT"
ckno "the sysfs fallback does not pick wlan0" "== wlan0 ==" "$OUT"

# A tree with no type-1 (ARPHRD_ETHER) device at all: now the error is correct.
SYS2="$WORK/sys-none"; mkdir -p "$SYS2/class/net/wlan0"; printf '3' > "$SYS2/class/net/wlan0/type"
OUT="$(CZ_ETH_IFACE= CZ_ETH_SYS="$SYS2" NM_NO_ETH=1 bash "$ETH" status 2>&1)"; RC=$?
[ "$RC" -ne 0 ] && ok "no wired NIC exits non-zero" || bad "no wired NIC exited 0"
ck "reports no wired interface when there genuinely is none" "no wired interface found" "$OUT"

OUT="$(CZ_ETH_IFACE= bash "$ETH" status 2>&1)"
ck "nmcli detection is used when CZ_ETH_IFACE is unset" "== eth0 ==" "$OUT"

echo ""
echo "== link =="
run link
ck "shows negotiated speed and duplex" "100Mb/s full duplex" "$OUT"
ck "shows the MAC" "02:aa:bb:cc:dd:ee" "$OUT"
ck "strips ethtool's tab: driver aligned" "driver     r8152" "$OUT"
ck "strips ethtool's tab: autoneg aligned" "autoneg    on" "$OUT"
ck "Link detected matches (needs the tab stripped)" "link       yes" "$OUT"
ckno "no raw tab-indented label leaks through" "        auto-negotiation" "$OUT"
width_ok "$OUT" && ok "link output fits 53 columns" || bad "link output exceeds 53 columns"

printf '0' > "$NIC/carrier"
run link
ck "no carrier is reported as no cable" "no carrier" "$OUT"
ckno "does not invent a speed with no link" "100Mb/s" "$OUT"
printf '1' > "$NIC/carrier"
printf 'Unknown!' > "$NIC/speed"
run link
ck "Unknown! speed renders as unknown, not raw" "speed      unknown" "$OUT"
ckno "no raw Unknown! in output" "Unknown!" "$OUT"
printf '100' > "$NIC/speed"

echo ""
echo "== lease =="
run lease
ck "shows the DHCP address" "address    192.168.50.10/24" "$OUT"
ck "shows the gateway" "gateway    192.168.50.1" "$OUT"
ck "shows DNS" "dns        192.168.50.2 1.1.1.1" "$OUT"
ck "default route is summarised, not dumped" "route      default via 192.168.50.1" "$OUT"
ckno "no 81-column ip route line" "proto dhcp src" "$OUT"
width_ok "$OUT" && ok "lease output fits 53 columns" || bad "lease output exceeds 53 columns"
OUT="$(IP_NO_ADDR=1 NM_ADDR= bash "$ETH" lease 2>&1)"
ck "missing lease says so and suggests what to check" "no IPv4 lease on eth0" "$OUT"

echo ""
echo "== status =="
run status
ck "reports link up with speed" "link       up 100Mb/s full duplex" "$OUT"
ck "gateway reachability is labelled gw ping, not a second gateway" "gw ping    reachable" "$OUT"
n=$(grep -c '^gateway' <<<"$OUT")
[ "$n" -eq 1 ] && ok "the word 'gateway' appears exactly once ($n)" || bad "'gateway' appears $n times, expected 1"
width_ok "$OUT" && ok "status output fits 53 columns" || bad "status output exceeds 53 columns"
printf '0' > "$NIC/carrier"
run status
ck "link down is reported before any probing" "DOWN (no cable)" "$OUT"
ckno "link down does not attempt a gateway ping" "gw ping" "$OUT"
printf '1' > "$NIC/carrier"

echo ""
echo "== lldp =="
# CDP fixture shaped like real managed-router output (see the lldpcli stub);
# all identifiers synthetic.
run lldp
ck "iface is the interface, not the trailing Time field" "iface      eth0" "$OUT"
ckno "the Time field does not leak into the output" "00:07:14" "$OUT"
ck "reports the discovery protocol (CDP here, not LLDP)" "via        CDPv1" "$OUT"
ck "parses the switch name" "switch     core-sw-01" "$OUT"
ck "strips the local chassis token" "chassis    core-sw-01" "$OUT"
ck "parses the management IP" "mgmtip     10.0.0.254" "$OUT"
ck "parses the first SysDescr line" "descr      ExampleOS running on" "$OUT"
ck "keeps the wrapped SysDescr continuation, colons and all" "9.9.9 2020-01-01 00:00:00" "$OUT"
ck "strips the PortID type token (ifname)" "port       Gi0/1" "$OUT"
ck "parses the port description" "portname   Gi0/1" "$OUT"
ck "parses the capability" "cap        Router, on" "$OUT"
ckno "does not emit a TTL row" "ttl " "$OUT"
width_ok "$OUT" && ok "lldp output fits 53 columns" || bad "lldp output exceeds 53 columns"

# The LLDP variant, with VLAN TLVs and the mac/local identifier forms.
OUT="$(LLDP_VLAN=1 bash "$ETH" lldp 2>&1)"
ck "LLDP variant: parses the switch name" "switch     core-switch-01" "$OUT"
ck "LLDP variant: strips the mac chassis token" "chassis    02:11:22:33:44:55" "$OUT"
ck "LLDP variant: strips the local PortID token" "port       Gi0/12" "$OUT"
ck "LLDP variant: parses VLANs" "vlan       10" "$OUT"
ck "LLDP variant: reports the protocol" "via        LLDP" "$OUT"
width_ok "$OUT" && ok "lldp (LLDP variant) fits 53 columns" || bad "lldp (LLDP variant) exceeds 53 columns"
OUT="$(LLDP_EMPTY=1 bash "$ETH" lldp 2>&1)"
ck "no neighbour explains that home gear does not advertise" "no LLDP/CDP neighbour on eth0" "$OUT"
ck "no-neighbour case mentions unmanaged switches" "unmanaged switch" "$OUT"
OUT="$(LLDP_PERM_DENIED=1 bash "$ETH" lldp 2>&1)"; RC=$?
[ "$RC" -ne 0 ] && ok "an lldpd permission error exits non-zero" || bad "permission error exited 0"
ck "an lldpd error is surfaced, not swallowed" "could not query lldpd" "$OUT"

echo ""
echo "== ping =="
run ping
ck "pins the ping to the wired interface" "via        eth0" "$OUT"
ck "defaults to the gateway and says so" "(default gateway)" "$OUT"
ck "reports loss statistics" "packet loss" "$OUT"
run ping 192.168.50.99
ck "accepts an explicit target" "target     192.168.50.99" "$OUT"
OUT="$(PING_FAIL=1 bash "$ETH" ping 2>&1)"
ck "a failed ping reports 100% loss" "100% packet loss" "$OUT"

echo ""
echo "== dns =="
run dns router.local
ck "reports a successful resolution" "result     ok" "$OUT"
ck "shows the address" "192.168.50.2" "$OUT"
OUT="$(GETENT_V4_FAIL=router.local bash "$ETH" dns router.local 2>&1)"; RC=$?
[ "$RC" -ne 0 ] && ok "a failed lookup exits non-zero" || bad "failed lookup exited 0"
ck "a failed lookup says FAILED" "FAILED" "$OUT"
OUT="$(GETENT_V4_FAIL=v6only.example GETENT_V6_OK=1 bash "$ETH" dns v6only.example 2>&1)"
ck "IPv6-only is not misreported as broken DNS" "IPv6 resolves, so DNS works" "$OUT"

echo ""
echo "== arp =="
run arp
ck "reports how many hosts were found, matching the rows shown" "found      2 host(s)" "$OUT"
# "  " + %-16s + " " + MAC: a 12-char address leaves 5 spaces before the MAC.
ck "MAC is taken from the token after lladdr, not a fixed column" "192.168.50.1     02:11:22:33:44:55" "$OUT"
ck "shows the neighbour state" "REACHABLE" "$OUT"
ckno "FAILED (non-answering) entries are dropped" "FAILED" "$OUT"
ckno "IPv6 neighbours are excluded from an IPv4 sweep" "fe80::" "$OUT"
ck "mentions the pacing rationale" "ARP-inspection limits" "$OUT"
# The headline count and the list under it must agree. They did not when the
# count came from a separate, less filtered `ip neigh` query.
found_n=$(sed -n 's/^found      \([0-9]*\) host.*/\1/p' <<< "$OUT")
rows_n=$(grep -cE '^  [0-9]+\.[0-9]+\.[0-9]+\.[0-9]+ ' <<< "$OUT" || true)
if [ -n "$found_n" ] && [ "$found_n" = "$rows_n" ]; then
    ok "found count ($found_n) matches the rows actually printed ($rows_n)"
else
    bad "found count ($found_n) does not match rows printed ($rows_n)"
fi
width_ok "$OUT" && ok "arp output fits 53 columns" || bad "arp output exceeds 53 columns"
OUT="$(IP_ADDR=10.0.0.5/16 bash "$ETH" arp 2>&1)"; RC=$?
[ "$RC" -ne 0 ] && ok "a non-/24 sweep is refused rather than half-run" || bad "non-/24 sweep exited 0"
ck "a non-/24 explains the cap and still lists known neighbours" "deliberately capped at a /24" "$OUT"

echo ""
echo "== ports =="
OUT="$(NC_OPEN='22 443' bash "$ETH" ports 192.168.50.9 2>&1)"
ck "POSITIVE CONTROL: an open port is actually reported open" "22     open" "$OUT"
ck "counts the open ports" "open       2 port(s)" "$OUT"
ck "counts the closed ports" "closed     14 port(s) of 16" "$OUT"
OUT="$(NC_OPEN='' bash "$ETH" ports 192.168.50.9 2>&1)"
ck "all-closed still reports the total, so it is distinguishable from a broken probe" "closed     16 port(s) of 16" "$OUT"
ckno "all-closed reports zero open" "open       2" "$OUT"
width_ok "$OUT" && ok "ports output fits 53 columns" || bad "ports output exceeds 53 columns"

echo ""
echo "== trace =="
OUT="$(TRACE_HOP=192.168.50.1 TRACE_REACH=3 bash "$ETH" trace 1.1.1.1 2>&1)"
ck "hop 1 is the responder, not this host's own address" "1  192.168.50.1" "$OUT"
ckno "does not report the ping header's source as a hop" "1  192.168.50.10" "$OUT"
ck "the final hop is marked reached with its rtt" "(reached)" "$OUT"
ck "shows the rtt of the reached hop" "3.48 ms" "$OUT"
ck "the reached hop is the trace target, not this host" "3  1.1.1.1" "$OUT"
width_ok "$OUT" && ok "trace output fits 53 columns" || bad "trace output exceeds 53 columns"
# The bug this guards against showed up on the device at hop 1, tracing the
# gateway itself, so a multi-hop case alone cannot reproduce it: with the
# unanchored parse the reached hop came back as this host's own address and the
# assertions above still passed. Pin the one-hop case explicitly.
OUT="$(TRACE_REACH=1 TRACE_RTT=0.71 bash "$ETH" trace 1.1.1.1 2>&1)"
ck "a one-hop target reports the target as hop 1" "1  1.1.1.1" "$OUT"
ckno "a one-hop trace does not report the local source as hop 1" "1  192.168.50.10" "$OUT"

echo ""
echo "== interface =="
run --help
ck "help lists the status command" "cz-eth [status]" "$OUT"
ck "help attributes the upstream project and its licence" "LAN Devil (MIT)" "$OUT"
run bogus-command
[ "$RC" -ne 0 ] && ok "an unknown subcommand exits non-zero" || bad "unknown subcommand exited 0"
ck "an unknown subcommand still prints usage" "unknown command: bogus-command" "$OUT"

echo ""
if [ "$fail" -eq 0 ]; then
    echo "all cz-eth tests passed"
else
    echo "SOME cz-eth tests FAILED"
fi
exit "$fail"
