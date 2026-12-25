#!/bin/bash -e
install -D -m 0755 files/cz-status        "${ROOTFS_DIR}/usr/local/bin/cz-status"
install -D -m 0755 files/cz-net           "${ROOTFS_DIR}/usr/local/bin/cz-net"
install -D -m 0755 files/cz-camera-present "${ROOTFS_DIR}/usr/local/bin/cz-camera-present"
install -D -m 0755 files/cz               "${ROOTFS_DIR}/usr/local/bin/cz"
install -D -m 0644 files/cz-tmux.conf     "${ROOTFS_DIR}/etc/cz-tmux.conf"
install -D -m 0644 files/cz-autostart.sh  "${ROOTFS_DIR}/etc/profile.d/cz-autostart.sh"
install -D -m 0644 files/99-quiet-console.conf "${ROOTFS_DIR}/etc/sysctl.d/99-quiet-console.conf"
install -d "${ROOTFS_DIR}/etc/cloud"
touch "${ROOTFS_DIR}/etc/cloud/cloud-init.disabled"
install -D -m 0644 files/10-cz-issue.conf \
  "${ROOTFS_DIR}/etc/systemd/system/getty@tty1.service.d/10-cz-issue.conf"
# The monitor console gets its own banner and a cleared screen. Without this it
# inherits agetty's default issue file, and --noclear stacks a copy of it on
# every getty start.
install -D -m 0644 files/10-cz-monitor.conf \
  "${ROOTFS_DIR}/etc/systemd/system/getty@tty2.service.d/10-cz-monitor.conf"
# All three banners live under /etc/cz, a directory no package owns. /etc/issue
# and /etc/issue.net are base-files conffiles: writing ours into them made every
# base-files upgrade ask "What would you like to do about /etc/issue?", and
# taking the maintainer's version replaced the panel box and dropped the SSH
# banner. agetty accepts --issue-file and sshd accepts Banner <path>, so Debian's
# own copies stay exactly as shipped and can never prompt about them.
install -D -m 0644 files/issue.monitor "${ROOTFS_DIR}/etc/cz/issue.monitor"
install -D -m 0644 files/issue.ssh     "${ROOTFS_DIR}/etc/cz/issue.ssh"
# Release version, readable on the device as /etc/cz/version, so "which release
# is on this card" is a `cat` instead of correlating /etc/rpi-issue's git stamp
# against the repo by hand. CZ_VERSION comes from the tracked VERSION file and
# is exported by build.sh; fail loudly rather than write an empty file.
: "${CZ_VERSION:?CZ_VERSION is not set - build.sh must export it from VERSION}"
printf '%s\n' "${CZ_VERSION}" > "${ROOTFS_DIR}/etc/cz/version"
chmod 0644 "${ROOTFS_DIR}/etc/cz/version"
install -D -m 0644 files/99-cz-banner.conf \
  "${ROOTFS_DIR}/etc/ssh/sshd_config.d/99-cz-banner.conf"
# Earlier builds sed-ed `Banner /etc/issue.net` into the packaged sshd_config.
# No package owns that file, so the line would linger in a cached rootfs forever;
# drop it now that the drop-in above carries the banner.
if [ -f "${ROOTFS_DIR}/etc/ssh/sshd_config" ]; then
    sed -i '/^Banner[[:space:]]/d' "${ROOTFS_DIR}/etc/ssh/sshd_config"
fi
# Regenerates the panel banner as a bordered box before each login prompt. The
# static files/issue.panel installed below is the fallback, visible only if this
# fails. There is deliberately no NetworkManager hook to repaint the banner once
# DHCP completes: getty starts ~17s before the lease arrives, and restarting it to
# refresh the box clears the screen and discards a half-typed username.
install -D -m 0755 files/cz-issue "${ROOTFS_DIR}/usr/local/sbin/cz-issue"
install -D -m 0644 files/cz-motd.sh "${ROOTFS_DIR}/etc/profile.d/cz-motd.sh"
install -D -m 0644 files/motd      "${ROOTFS_DIR}/etc/motd"
# Cache hygiene: a rootfs left over from an earlier build still carries the
# banners this script used to write into base-files' conffiles, so the upgrade
# prompt would outlive the change above. Deleting them is not enough - dpkg also
# prompts about a conffile the admin deleted - so put Debian's own copies back
# using dpkg's confmiss force, documented as "always install missing config
# files". Guarded on the content we used to write, so a pristine rootfs never
# needs the network.
if grep -q 'C A R D P U T E R' "${ROOTFS_DIR}/etc/issue" 2>/dev/null \
   || grep -q 'CardputerZero' "${ROOTFS_DIR}/etc/issue.net" 2>/dev/null; then
    rm -f "${ROOTFS_DIR}/etc/issue" "${ROOTFS_DIR}/etc/issue.net"
    on_chroot << 'CHROOT'
apt-get install -y --reinstall -o Dpkg::Options::="--force-confmiss" base-files
CHROOT
fi
# Retired monitor banner path, from before the banners moved under /etc/cz.
rm -f "${ROOTFS_DIR}/etc/issue.cz-monitor"
if [ -d "${ROOTFS_DIR}/etc/update-motd.d" ]; then
    chmod -x "${ROOTFS_DIR}"/etc/update-motd.d/* 2>/dev/null || true
fi
install -D -m 0644 files/tca8418_keypad_m5stack_keymap.map \
  "${ROOTFS_DIR}/usr/share/keymaps/tca8418_keypad_m5stack_keymap.map"
install -D -m 0755 files/cz-keymap "${ROOTFS_DIR}/usr/local/sbin/cz-keymap"
install -D -m 0644 files/cz-console-switch.map "${ROOTFS_DIR}/usr/share/keymaps/cz-console-switch.map"
install -D -m 0644 files/cz-keymap.service "${ROOTFS_DIR}/etc/systemd/system/cz-keymap.service"
on_chroot << 'CHROOT'
systemctl enable cz-keymap.service
CHROOT
install -D -m 0644 files/issue.panel "${ROOTFS_DIR}/etc/cz/issue.panel"
install -D -m 0644 files/asound.conf "${ROOTFS_DIR}/etc/asound.conf"
# Shared 53x14 theme (palette, box drawing, hdr/row helpers) sourced by both
# cz-menu-theme, cz-record and cz-files, so it must be in place before they run.
# cz-signal.sh holds the WiFi bar scale and is sourced by the theme and cz-wifi,
# so it must sit next to them in /usr/local/lib. cz-standby.sh holds the idle
# screen-blank helpers and is sourced by cz-menu-theme, same requirement.
install -D -m 0644 files/cz-signal.sh "${ROOTFS_DIR}/usr/local/lib/cz-signal.sh"
install -D -m 0644 files/cz-standby.sh "${ROOTFS_DIR}/usr/local/lib/cz-standby.sh"
install -D -m 0644 files/cz-theme.sh  "${ROOTFS_DIR}/usr/local/lib/cz-theme.sh"
install -D -m 0755 files/cz-menu "${ROOTFS_DIR}/usr/local/bin/cz-menu"
install -D -m 0755 files/cz-menu-theme "${ROOTFS_DIR}/usr/local/bin/cz-menu-theme"
install -D -m 0755 files/cz-ir "${ROOTFS_DIR}/usr/local/bin/cz-ir"
install -D -m 0755 files/cz-record "${ROOTFS_DIR}/usr/local/bin/cz-record"
# File transfer web UI. The server lives in /usr/local/lib next to the theme
# because cz-files launches it as a child rather than putting it on PATH.
install -D -m 0755 files/cz-files "${ROOTFS_DIR}/usr/local/bin/cz-files"
install -D -m 0755 files/cz-files-web.py "${ROOTFS_DIR}/usr/local/lib/cz-files-web.py"
install -D -m 0755 files/cz-font "${ROOTFS_DIR}/usr/local/bin/cz-font"
install -D -m 0755 files/cz-output "${ROOTFS_DIR}/usr/local/bin/cz-output"
# The monitor is a plain console on tty2, which cz-display-switch maps to the
# HDMI fb, with getty@tty2 supplying the login. The kernel keymap in
# cz-console-switch.map then switches VTs in BOTH directions - something the
# cage+foot compositor could not do: once cage held the input seat the kernel
# keymap was bypassed, so the only way back to the panel was a foot keybinding,
# and that never fired. Retire the compositor stack. Purge the packages too,
# because pi-gen's cached rootfs keeps installed anything dropped from
# 00-packages (the same trap 4cf5032 hit with files).
on_chroot << 'CHROOT'
systemctl disable cz-cage-watcher.service seatd.service 2>/dev/null || true
apt-get purge -y cage foot seatd
CHROOT

# Boot-time pruning of two units that are provably no-ops on this hardware,
# each verified on the 8e0ee1a card rather than assumed:
#   rpi-eeprom-update  logs "Device does not have a Raspberry Pi bootloader
#                      EEPROM (e.g. Pi 4 or Pi 5). Skipping bootloader update."
#   e2scrub_reap       reaps LVM snapshots; `vgs` reports 0 volume groups.
# Deliberately NOT disabled, despite being candidates on paper:
#   bluetooth      - two working adapters (hci0, hci1); the "Failed to set
#                    mode: Failed (0x03)" lines are benign, not dead hardware.
#   sshswitch      - ssh.service is enabled by its own symlink in the image and
#                    /boot/ssh is absent, so this unit currently no-ops, but it
#                    is the documented way to turn SSH on from the boot
#                    partition and 0.63s is not worth losing that.
on_chroot << 'CHROOT'
systemctl disable rpi-eeprom-update.service e2scrub_reap.service 2>/dev/null || true
CHROOT
# Cached rootfses keep files from earlier builds; the frozen-frame monitor
# stack was retired in 0494215 and the compositor that replaced it is retired
# here, so remove both explicitly along with their enable symlinks.
rm -f "${ROOTFS_DIR}/usr/local/sbin/cz-monitor-view" \
      "${ROOTFS_DIR}/usr/local/sbin/cz-monitor-repaint" \
      "${ROOTFS_DIR}/usr/local/bin/cz-monitor-shell" \
      "${ROOTFS_DIR}/etc/systemd/system/cz-monitor-view.service" \
      "${ROOTFS_DIR}/etc/systemd/system/cz-monitor-tty2.service" \
      "${ROOTFS_DIR}/etc/systemd/system/cz-monitor-repaint.service" \
      "${ROOTFS_DIR}/etc/systemd/system/cz-monitor-repaint.path" \
      "${ROOTFS_DIR}/etc/systemd/system/multi-user.target.wants/cz-monitor-view.service" \
      "${ROOTFS_DIR}/etc/systemd/system/multi-user.target.wants/cz-monitor-tty2.service" \
      "${ROOTFS_DIR}/etc/systemd/system/multi-user.target.wants/cz-monitor-repaint.path" \
      "${ROOTFS_DIR}/usr/local/bin/cz-monitor-session" \
      "${ROOTFS_DIR}/usr/local/sbin/cz-cage-watcher" \
      "${ROOTFS_DIR}/etc/systemd/system/cz-cage.service" \
      "${ROOTFS_DIR}/etc/systemd/system/cz-cage-watcher.service" \
      "${ROOTFS_DIR}/etc/systemd/system/multi-user.target.wants/cz-cage.service" \
      "${ROOTFS_DIR}/etc/systemd/system/multi-user.target.wants/cz-cage-watcher.service" \
      "${ROOTFS_DIR}/etc/foot/foot.ini"
HN=$(cat "${ROOTFS_DIR}/etc/hostname")
sed -i '/^127\.0\.1\.1[[:space:]]/d' "${ROOTFS_DIR}/etc/hosts"
printf '127.0.1.1\t%s\n' "$HN" >> "${ROOTFS_DIR}/etc/hosts"
install -D -m 0755 files/cz-camera "${ROOTFS_DIR}/usr/local/bin/cz-camera"
install -D -m 0644 files/Camera_1.0.4_m5stack1_arm64.deb "${ROOTFS_DIR}/tmp/camera.deb"
on_chroot << 'CHROOT'
apt-get install -y /tmp/camera.deb
rm -f /tmp/camera.deb
CHROOT
install -D -m 0755 files/cz-news          "${ROOTFS_DIR}/usr/local/bin/cz-news"
install -D -m 0644 files/newsboat-urls    "${ROOTFS_DIR}/usr/share/cz/newsboat-urls"
install -D -m 0644 files/newsboat-config  "${ROOTFS_DIR}/usr/share/cz/newsboat-config"
install -D -m 0755 files/cz-wifi "${ROOTFS_DIR}/usr/local/bin/cz-wifi"
install -D -m 0755 files/cz-eth  "${ROOTFS_DIR}/usr/local/bin/cz-eth"
# SSH client (Network -> SSH) and expression calculator (System -> Calculator).
# No new packages: openssh-client comes with the ssh server package, and
# cz-calc is pure-stdlib python3.
install -D -m 0755 files/cz-ssh  "${ROOTFS_DIR}/usr/local/bin/cz-ssh"
install -D -m 0755 files/cz-calc "${ROOTFS_DIR}/usr/local/bin/cz-calc"
# CV-Recon's vendored modules. 0644, not 0755: they are imported by cz-recon,
# never executed, and tui.py's own __main__ guard is not the entry point we use.
# UPSTREAM and LICENSE travel with the source so the provenance and the MIT
# notice are on the device, not just in the build tree.
install -D -m 0755 files/cz-recon          "${ROOTFS_DIR}/usr/local/bin/cz-recon"
install -D -m 0644 files/cz-recon-src/tui.py   "${ROOTFS_DIR}/usr/local/lib/cz-recon/tui.py"
install -D -m 0644 files/cz-recon-src/recon.py "${ROOTFS_DIR}/usr/local/lib/cz-recon/recon.py"
install -D -m 0644 files/cz-recon-src/i18n.py  "${ROOTFS_DIR}/usr/local/lib/cz-recon/i18n.py"
install -D -m 0644 files/cz-recon-src/UPSTREAM "${ROOTFS_DIR}/usr/local/lib/cz-recon/UPSTREAM"
install -D -m 0644 files/cz-recon-src/LICENSE  "${ROOTFS_DIR}/usr/local/lib/cz-recon/LICENSE"
# FULL-MODE NMAP - AN EXPLICIT PRIVILEGE GRANT, chosen by the user 2026-12-13.
# /usr/bin/nmap gets cap_net_raw,cap_net_admin,cap_net_bind_service so cz-recon
# can run SYN, OS-detection and UDP scans as the login user rather than in
# nmap's "limited" mode. This is the only capability-bearing binary in the
# image; nothing else here is setcap'd.
#
# The symlink is load-bearing, not cosmetic. recon.nmap_base() takes the
# privileged path only when /usr/lib/cybervaras-recon/nmap-cap exists, is
# executable and is non-empty - and os.path.getsize/os.access both follow
# symlinks. Pointing that name at the real binary keeps exactly ONE nmap, which
# is strictly better than upstream's private *copy*: `apt upgrade nmap` replaces
# the binary and drops its file capabilities, so the app fails safe back to
# limited mode instead of silently running a stale privileged copy. Re-apply
# setcap after an nmap upgrade to restore full mode.
#
# The caps survive export because export-image/prerun.sh rsyncs with -aHAXx
# (X = xattrs) and security.capability is an xattr. Absolute paths because
# setcap/getcap live in /usr/sbin, which is not always on PATH.
install -d "${ROOTFS_DIR}/usr/lib/cybervaras-recon"
ln -sfn /usr/bin/nmap "${ROOTFS_DIR}/usr/lib/cybervaras-recon/nmap-cap"
# HOST-SIDE, deliberately NOT on_chroot. build.sh exports
# CAPSH_ARG="--drop=cap_setfcap" unless SETFCAP=1, so setcap inside the chroot
# always fails with "unable to set CAP_SETFCAP effective capability: Operation
# not permitted" - observed failing the build on 2026-12-13. pi-gen's SETFCAP=1
# knob would lift the drop, but config is gitignored, so that fix would not
# travel with the repo, and README warns it enables capabilities for the whole
# rootfs. File capabilities are an architecture-independent xattr, so the host's
# setcap writes them onto the arm64 binary directly: build.sh runs as host root
# (it requires uid 0) and the drop applies only to capsh-wrapped chroot commands.
/usr/sbin/setcap cap_net_raw,cap_net_admin,cap_net_bind_service+eip "${ROOTFS_DIR}/usr/bin/nmap"
/usr/sbin/getcap "${ROOTFS_DIR}/usr/bin/nmap"
# DJI 4G dongle manager (dj4ghub): single-file Python front end plus the
# upstream dji4g backend it drives. Both are vendored (see
# files/dji4ghub-src/UPSTREAM and files/dji4g-src/UPSTREAM for the pinned
# commits and licences) and installed at the paths dj4ghub's own installer
# uses, so a later `dji4ghub install` recognises the deployed copy instead of
# duplicating it. The launcher's DJI 4G entry (key d) runs `dji4ghub compact`.
install -D -m 0755 files/dji4ghub "${ROOTFS_DIR}/usr/local/bin/dji4ghub"
install -D -m 0755 files/dji4ghub-src/dji4ghub.py \
  "${ROOTFS_DIR}/opt/dji4g-hub/dji4ghub.py"
install -D -m 0644 files/dji4ghub-src/UPSTREAM "${ROOTFS_DIR}/opt/dji4g-hub/UPSTREAM"
install -D -m 0644 files/dji4ghub-src/LICENSE  "${ROOTFS_DIR}/opt/dji4g-hub/LICENSE"
install -D -m 0755 files/dji4g-src/dji4g "${ROOTFS_DIR}/usr/local/bin/dji4g"
install -D -m 0644 files/dji4g-src/UPSTREAM "${ROOTFS_DIR}/usr/local/lib/dji4g/UPSTREAM"
install -D -m 0644 files/dji4g-src/LICENSE  "${ROOTFS_DIR}/usr/local/lib/dji4g/LICENSE"
# Expose the module's AT ports on every boot. Without this dji4g only registers
# 2ca3:4006 with the option driver during `dji4g connect`, so a fresh boot has
# no /dev/ttyUSB* for status, APN detection or first-time ECM setup.
install -D -m 0644 files/dji4ghub-src/99-dji4g-hub.rules \
  "${ROOTFS_DIR}/etc/udev/rules.d/99-dji4g-hub.rules"
# Apply the same dji4g source patches dj4ghub's installer applies on the device
# (AT-port scan order and single-fd AT/SMS helpers). Doing it at build time
# means the shipped backend already has them. patch_dji4g_source is idempotent;
# fail the build rather than ship an unpatched backend if a re-vendored dji4g
# is not recognised.
on_chroot << 'CHROOT'
python3 - <<'PY'
import importlib.util
import pathlib
import sys

SBIN_MARKER = "# CZ_SBIN_PATH"

spec = importlib.util.spec_from_file_location(
    "dji4ghub", "/opt/dji4g-hub/dji4ghub.py")
mod = importlib.util.module_from_spec(spec)
sys.modules["dji4ghub"] = mod
sys.dont_write_bytecode = True   # keep __pycache__ out of the rootfs
spec.loader.exec_module(mod)

path = pathlib.Path("/usr/local/bin/dji4g")
source = path.read_text(encoding="utf-8")
patched = mod.patch_dji4g_source(source)
missing = [m for m in (mod.DJI4G_PATCH_MARKER, mod.DJI4G_HELPER_MARKER,
                       mod.DJI4G_SMS_MARKER) if m not in patched]
if missing:
    raise SystemExit("dji4g not recognised by dj4ghub's patch (missing "
                     + ", ".join(missing) + "); re-vendor dji4g and dj4ghub "
                     "together")

# Our one addition, applied AFTER dj4ghub's patch so it cannot disturb the
# regexes that patch matches on. dji4g picks its DHCP client with a bare
# `command -v dhclient`, and dhclient lives in /usr/sbin - which a login shell
# does not have on PATH. Run straight from SSH it therefore exits 4 with
# "ERROR: DHCP client required" even though isc-dhcp-client is installed. The
# menu never hits this (dji4ghub escalates through sudo, whose secure_path
# includes /usr/sbin), but a direct invocation is a confusing dead end. cz-eth
# solves the same trap the same way, by setting PATH itself. Prepend rather than
# replace so a caller's own PATH survives - cz-eth documents why a hardcoded
# PATH is hostile to test mocks - and guard the empty case, because a trailing
# colon would put the current directory on PATH.
if SBIN_MARKER not in patched:
    lines = patched.split("\n")
    if not lines or not lines[0].startswith("#!"):
        raise SystemExit("dji4g has no shebang; cannot insert the PATH line")
    lines.insert(1, 'PATH="/usr/local/sbin:/usr/sbin:/sbin${PATH:+:$PATH}"  '
                    + SBIN_MARKER)
    patched = "\n".join(lines)

if patched != source:
    path.write_text(patched, encoding="utf-8")
path.chmod(0o755)
PY
CHROOT
# The wavemon-on-tty2 monitor is retired: a curses app bound to a terminal the
# menu does not own put all its behaviour in VT/getty plumbing, and it never
# became reliable. cz-recon replaces it as a plain console child of the menu.
# A cached rootfs keeps both the files whose install lines just disappeared and
# the package dropped from 00-packages - the same trap the compositor retirement
# below documents - so remove them explicitly rather than trusting the delta.
rm -f "${ROOTFS_DIR}/usr/local/bin/cz-wifi-monitor" \
      "${ROOTFS_DIR}/usr/local/lib/cz-wavemon-run" \
      "${ROOTFS_DIR}/usr/local/lib/cz-wavemon-restore" \
      "${ROOTFS_DIR}/etc/systemd/system/cz-wavemon.service"
on_chroot << 'CHROOT'
apt-get purge -y wavemon
CHROOT
install -D -m 0755 files/cz-hostname "${ROOTFS_DIR}/usr/local/bin/cz-hostname"
install -D -m 0755 files/cz-splash "${ROOTFS_DIR}/usr/local/bin/cz-splash"
install -D -m 0755 files/cz-firstboot "${ROOTFS_DIR}/usr/local/bin/cz-firstboot"
install -D -m 0644 files/cz-splash.rgb565 "${ROOTFS_DIR}/usr/share/cz/cz-splash.rgb565"
install -D -m 0644 files/cz-ping.wav "${ROOTFS_DIR}/usr/share/cz/cz-ping.wav"
install -D -m 0644 files/cz-splash.service "${ROOTFS_DIR}/etc/systemd/system/cz-splash.service"
install -D -m 0644 files/cz-firstboot.service "${ROOTFS_DIR}/etc/systemd/system/cz-firstboot.service"
# cz-eth reads LLDP/CDP neighbours through lldpd, which by default also
# advertises this device. -r makes it receive-only, so plugging into a managed
# network does not announce the CardputerZero to the switch, and -c keeps it
# listening for CDP, which Cisco gear speaks instead of LLDP. Both flags are
# documented in lldpd(8). Debian's unit runs
#   ExecStart=/usr/sbin/lldpd $DAEMON_ARGS $LLDPD_OPTIONS
# with EnvironmentFile=-/etc/default/lldpd, so that file is the supported knob.
# Written here, after 00-packages, so the package install cannot clobber it.
printf '%s\n' 'DAEMON_ARGS="-r -c"' > "${ROOTFS_DIR}/etc/default/lldpd"
on_chroot << 'CHROOT'
systemctl enable cz-splash.service
systemctl enable cz-firstboot.service
systemctl enable getty@tty2.service
systemctl enable lldpd.service
CHROOT
