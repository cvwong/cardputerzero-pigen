# DJI 4G diagnostics: what key `7` runs, and what it was measured to cost

`dj4ghub`'s two long-action budgets — `CONNECT_TIMEOUT = 180` and
`DIAGNOSTIC_TIMEOUT = 240` — were derived by reading the vendored `dji4g`'s
sleeps and per-command timeouts. On 2026-12-26 they were measured on hardware:
a Cardputer Zero running image 1.2 (`b7d8757`, dj4ghub 2.11.0, dji4g v2.0.0)
with a real 4G dongle attached. This records what was measured, what it does not
cover, and why the budgets stay where they are.

`tests/cz-dji4ghub.sh` pins the code facts asserted below, so a re-vendor that
changes any of them fails the suite.

## Identifiers are omitted on purpose

Only durations, step names, AT verbs and driver names appear here. No addresses,
MACs, USB vendor/product IDs, modem model, hostname or account name — this repo
is public, and those values describe somebody's live network. Do not "make it
realistic" by pasting device output back in.

## Panel key `d` → `7` runs `sudo dji4g debug connectivity`

`cz-menu-theme` maps `d|D` to `dji4ghub compact`, and key `7` in both the compact
and the text menu dispatches `["debug", "connectivity"]` under
`DIAGNOSTIC_TIMEOUT`. The front end's `dji4g_prefix()` then prepends `sudo` to
**every** `dji4g` call unless it is already root. Its signature takes no action
argument, so it cannot allowlist by action, and there is no `PRIVILEGED`-style
table anywhere in the file. Four sites print `--- Executing: sudo dji4g …`
before running — both menus, the CLI's `sms send`, and the GUI log that this
image does not ship.

So a bare `dji4g debug connectivity` typed over SSH is **not** the panel's code
path. Same arguments, different privileges, and the difference changes what the
output means (below).

## Measured: the diagnostic on a working connection

| run | steps | `Total time:` | remote elapsed | rc |
| --- | --- | --- | --- | --- |
| 1 | 15/15 OK | 11 s | 12 s | 0 |
| 2 | 15/15 OK | 10 s | 11 s | 0 |
| 3 | 15/15 OK | 10 s | 11 s | 0 |

`Total time:` is the diagnostic's own counter; "remote elapsed" wraps the call in
`date +%s` on the card, so it adds process startup. Run 2 was also timed from the
workstation at 12 s including the ssh handshake. Each run printed
`RESULT: 4G connection fully operational`, against a 240 s budget: roughly 24×
headroom. Every step took the already-configured branch — PDP context "Already
active", interface holding its lease, default route present — so this is the
happy path and nothing else.

## Measured: a cold connect

`sudo dji4g disconnect`, then `sudo dji4g connect`, timed from the card's own
journal rather than from an observer's clock:

| offset | event | source |
| --- | --- | --- |
| 0 s | `sudo` logs `COMMAND=/usr/local/bin/dji4g connect` | journal |
| +24 s | `usbcore: registered new interface driver rndis_host` | kernel |
| +25 s | `option` binds all four `ttyUSB` ports | kernel |
| +28 s | `cdc_ether` registers the ECM interface | kernel |
| +29.2 s | interface holds its lease, module default route is back | 0.5 s poll |

**29 s against `CONNECT_TIMEOUT = 180`** — about 6× headroom, split as ~25 s of
modprobe / CFUN / USB re-enumeration before the AT ports return, ~3 s for
`cdc_ether`, then ~1.2 s for DHCP plus route. `dhclient` got an offer
immediately, so the 30–45 s no-offer stall behind the original ~85 s estimate
never happened.

## Why the slow path cannot be reproduced on purpose

* `disconnect` unbinds `option` as well as `cdc_ether`, so the AT port disappears
  with it. `debug connectivity` is gated on `_need_connect`, which requires an AT
  port, so it exits before step 1 with `Not connected. Drivers not loaded.` —
  "disconnect, then diagnose" measures nothing. That same gate is why key `7`
  cannot burn the 240 s budget when the dongle is gone.
* Neither vendored file ever sends `AT+CGACT=0`: the tool's only teardown is the
  driver unbind above.
* Doing it by hand does not work either. `AT+CGACT=0,<cid>` against the internet
  context returns a bare `ERROR` and the context stays active, while
  `AT+CGACT=1,1` is accepted. That context is the active default EPS bearer
  (`AT+CGCONTRDP=1` returns its dynamic address and DNS; `AT+CEREG: 0,1` is
  registered, home network), and a UE may not deactivate its default bearer
  locally — 3GPP TS 24.301 §6.5.1. That reading is an inference from the spec
  plus the observed `ERROR`, not a cause the modem reported.

## What an unprivileged run cannot prove

`modprobe`, `driver_bind`, `dhclient` and `ip route add` all need root. When
`dhclient` cannot run, `net_dhcp_acquire` falls back to reading whatever address
the interface already has — so **step 12 prints `DHCP OK` regardless**. Read that
OK as "an address is present", never as "DHCP acquisition works". Only a root run
exercises the acquisition, and only a root run can stall on it.

## Conclusion: the budgets stay

10 s of 240 and 29 s of 180 on healthy hardware. Both budgets are insurance
against a silent DHCP server or a modem that needs re-enumerating, and the
failure they prevent is a false `command timed out` on a working setup — exactly
what the old 60 s default did. Nothing measured here justifies tightening them.

## Reproducing the measurement

* Timestamp the operator's action from the journal, not from your own polling
  clock: `journalctl | grep 'sudo.*COMMAND='` for the start, `journalctl -k` for
  the driver binds. A poll opened before the key was pressed overstates the
  duration by the operator's own hesitation — 41 s in the run above, which would
  have more than doubled the reported figure. The login account is in `adm`, so
  both are readable without root.
* Poll state without touching the AT port: `ls /dev/ttyUSB*`, `ip link show`,
  `ip -4 addr show`, `ip route show default`. Any `dji4g at` or `dji4g status`
  opens the same serial device the run in progress is using. Sample at 0.5 s and
  print only when the tuple changes.
* `readlink -f <interface>/driver` cannot prove a binding state — `-f`
  canonicalises a missing final component and exits 0, so it prints a path for an
  unbound interface too. Use `readlink -e`, or take the fact from the kernel log.
* Breaking the dongle does not cut an SSH session that arrives over Wi-Fi, because
  return traffic to that subnet matches the directly-connected route. It does take
  the card's own internet with it while the module's default route is down.
