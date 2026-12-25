#!/bin/bash -e

# Newer versions of raspberrypi-sys-mods set rfkill.default_state=0 to prevent
# radiating on 5GHz bands until the WLAN regulatory domain is set.
# Unfortunately, this also blocks bluetooth, so we whitelist the known
# on-board BT adapters here.

mkdir -p "${ROOTFS_DIR}/var/lib/systemd/rfkill/"
#           5                 miniuart 4      miniuart Zero   miniuart other  other
for addr in 107d50c000.serial 3f215040.serial 20215040.serial fe215040.serial soc; do
	echo 0 > "${ROOTFS_DIR}/var/lib/systemd/rfkill/platform-${addr}:bluetooth"
done

if [ -v WPA_COUNTRY ]; then
	on_chroot <<- EOF
		SUDO_USER="${FIRST_USER_NAME}" raspi-config nonint do_wifi_country "${WPA_COUNTRY}"
	EOF
elif [ -d "${ROOTFS_DIR}/var/lib/NetworkManager" ]; then
	# NetworkManager unblocks all WLAN devices by default. Prevent that:
	cat > "${ROOTFS_DIR}/var/lib/NetworkManager/NetworkManager.state" <<- EOF
		[main]
		WirelessEnabled=false
	EOF
fi

# NetworkManager forks `netplan` during startup, and netplan's CLI then runs
# `systemctl daemon-reload --no-ask-password`. A manager reload suspends
# systemd's entire job queue, measured here at 3429 / 3489 / 3784 / 3444 ms over
# four boots - which pushes network.target -> systemd-user-sessions ->
# getty@tty1 out by the same amount, leaving the login prompt ~5.6 s behind
# cz-splash on a 25.3 s boot. Caught with a temporary /proc poller:
#   NetworkManager -> netplan -> systemctl daemon-reload --no-ask-password
# netplan_cli/cli/utils.py's systemctl_daemon_reload(), called from
# commands/generate.py (unconditionally when --mapping is None).
#
# The reload is not pointless in general: `netplan generate` writes
# /run/systemd/system/netplan-ovs-cleanup.service plus a wants symlink, which
# systemd cannot see without a reload. On this image that unit is inert - its
# ConditionFileIsExecutable=/usr/bin/ovs-vsctl is unmet, so it is skipped and
# never reaches the journal - and there is no netplan configuration to generate
# from: /etc/netplan is empty, the only YAML anywhere is the distro default
# /usr/lib/netplan/00-network-manager-all.yaml (renderer: NetworkManager, no
# interfaces), and the single file the generator writes for NM,
# /run/NetworkManager/conf.d/10-globally-managed-devices.conf, is 0 bytes.
#
# So the guard skips the reload only when the system carries no netplan
# configuration of its own. Any YAML in /etc/netplan restores upstream behaviour
# exactly, so a card configured through netplan still gets its units loaded.
# CZ_NETPLAN_CONF_DIR overrides the directory for the same reason the cz-*
# scripts expose their own knobs: it lets tests/cz-netplan-reload-guard.sh
# exercise both branches without touching /etc/netplan.
#
# Guarded the way stage2/06-cpz-features guards the dji4g patch: fail the build
# rather than ship an unguarded reload if a netplan upgrade moves or rewrites the
# function. Do NOT purge netplan.io instead - `readelf -d /usr/sbin/NetworkManager`
# shows a hard DT_NEEDED on libnetplan.so.1, so removing the package stops
# NetworkManager from loading at all.
NETPLAN_UTILS="${ROOTFS_DIR}/usr/share/netplan/netplan_cli/cli/utils.py"
if [ -f "$NETPLAN_UTILS" ]; then
	python3 - "$NETPLAN_UTILS" <<'PY'
import pathlib
import sys

MARKER = "# CZ_NETPLAN_RELOAD_GUARD"

ORIGINAL = """def systemctl_daemon_reload():
    '''Reload systemd unit files from disk and re-calculate its dependencies'''
    subprocess.check_call(['systemctl', 'daemon-reload', '--no-ask-password'])
"""

GUARDED = """def systemctl_daemon_reload():
    '''Reload systemd unit files from disk and re-calculate its dependencies'''
    _cz_conf = os.environ.get('CZ_NETPLAN_CONF_DIR', '/etc/netplan')  """ \
    + MARKER + """
    try:
        _cz_files = os.listdir(_cz_conf)
    except OSError:
        return
    if not any(f.endswith(('.yaml', '.yml')) for f in _cz_files):
        return
    subprocess.check_call(['systemctl', 'daemon-reload', '--no-ask-password'])
"""

path = pathlib.Path(sys.argv[1])
source = path.read_text(encoding="utf-8")

if MARKER in source:
    print("netplan daemon-reload guard already present; leaving it alone")
    sys.exit(0)

if ORIGINAL not in source:
    raise SystemExit(
        "netplan's systemctl_daemon_reload() is not the shape this patch "
        "expects - a netplan upgrade moved or rewrote it. Re-read "
        "usr/share/netplan/netplan_cli/cli/utils.py and update the ORIGINAL "
        "block in stage2/02-net-tweaks/01-run.sh.")

# utils.py already imports os and subprocess at module level, so the guard needs
# no new import.
path.write_text(source.replace(ORIGINAL, GUARDED, 1), encoding="utf-8")
print("netplan daemon-reload guarded: skipped when no netplan YAML is configured")
PY
else
	echo "netplan.io is not installed; no daemon-reload guard to apply"
fi
