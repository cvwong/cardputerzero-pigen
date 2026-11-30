#!/bin/bash
# Tests that no image-build step writes a base-files conffile.
#
# /etc/issue and /etc/issue.net ship with base-files and are listed in its
# .conffiles. Writing the CardputerZero banners into them meant every base-files
# upgrade - which happens at each Debian point release, because /etc/issue embeds
# the release name - stopped to ask "What would you like to do about
# /etc/issue?". The default answer keeps ours, but taking the maintainer's
# version replaced the panel box; and export-image/02 truncated /etc/issue.net
# afterwards, so the image shipped an empty, locally modified conffile that
# sshd's Banner pointed straight at.
#
# The banners now live under /etc/cz, which no package owns. agetty reaches them
# with --issue-file, sshd with a Banner drop-in in /etc/ssh/sshd_config.d.
# Run: bash tests/cz-banner-conffiles.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
FEAT="$ROOT/stage2/06-cpz-features"
RUN="$FEAT/01-run.sh"
DROPIN="$FEAT/files/99-cz-banner.conf"
EXPORT="$ROOT/export-image/02-cz-firstboot/00-run.sh"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

# Every build script that can write into the rootfs.
scripts=$(find "$ROOT/stage0" "$ROOT/stage1" "$ROOT/stage2" "$ROOT/export-image" \
               -maxdepth 2 -name '*run.sh' 2>/dev/null)

echo "=== no build step installs over base-files' conffiles ==="
# Match the write, not the prose: 01-run.sh names both paths in comments and in
# the cache-hygiene block, so grepping for the path alone reports those. A bare
# '>' would too - the guard line redirects stderr. rm -f is legitimate: it is the
# first half of the confmiss restore asserted below.
hits=$(grep -nE '\$\{ROOTFS_DIR\}/etc/issue(\.net)?"' $scripts 2>/dev/null \
       | grep -vE ':[0-9]+:[[:space:]]*#' \
       | grep -E 'install |cp |sed -i |tee |: *>|>>' \
       | grep -v 'rm -f')
if [ -z "$hits" ]; then
    ok "no install/cp/sed/redirect targets /etc/issue or /etc/issue.net"
else
    bad "a build step writes a base-files conffile:
$hits"
fi

echo "=== the banners live under /etc/cz instead ==="
for f in issue.panel issue.monitor issue.ssh; do
    if grep -qE "^install -D -m 0644 files/$f .*\".*etc/cz/$f\"" "$RUN"; then
        ok "$f is installed to /etc/cz/$f, mode 0644"
    else
        bad "$f is not installed to /etc/cz/$f at mode 0644"
    fi
done
grep -qE '^OUT="\$\{CZ_ISSUE_OUT:-/etc/cz/issue\.panel\}"$' "$FEAT/files/cz-issue" \
    && ok "cz-issue regenerates /etc/cz/issue.panel by default" \
    || bad "cz-issue's default output path is not /etc/cz/issue.panel"

echo "=== the sshd banner comes from a drop-in, not the packaged config ==="
[ -f "$DROPIN" ] && ok "99-cz-banner.conf exists" || bad "the banner drop-in is missing"
grep -qE '^Banner /etc/cz/issue\.ssh$' "$DROPIN" \
    && ok "it sets Banner /etc/cz/issue.ssh" || bad "the drop-in does not set the banner path"
grep -qF '"${ROOTFS_DIR}/etc/ssh/sshd_config.d/99-cz-banner.conf"' "$RUN" \
    && ok "installed into sshd_config.d, which sshd_config Includes before its own directives" \
    || bad "the drop-in is never installed"
# sshd uses the first value obtained for a keyword. A Banner line sed-ed into the
# packaged sshd_config would sit below the Include, so it would not win, but it
# would leave two competing directives in the image. Strip comments first:
# 01-run.sh explains the retired sed in prose, and matching the explanation
# rather than the code is the trap the rest of this suite documents.
grep -v '^[[:space:]]*#' "$RUN" | grep -qF 'Banner /etc/issue.net' \
    && bad "01-run.sh seds a Banner into the packaged sshd_config again" \
    || ok "no Banner is written into the packaged sshd_config"

echo "=== export-image leaves the conffiles alone ==="
grep -qE '/etc/issue\.net' "$EXPORT" \
    && bad "export-image still touches /etc/issue.net" \
    || ok "export-image no longer truncates /etc/issue.net"

echo "=== a stale cached rootfs gets Debian's own copies back ==="
# pi-gen reuses work/<IMG_NAME>/stage2/rootfs, so a rootfs built before this
# change still carries the old banners. Deleting them is not enough: dpkg also
# prompts about a conffile the admin deleted, so the packaged originals have to be
# reinstalled. confmiss is dpkg's force for exactly that - "always install
# missing config files".
grep -qE 'rm -f "\$\{ROOTFS_DIR\}/etc/issue" "\$\{ROOTFS_DIR\}/etc/issue\.net"' "$RUN" \
    && ok "the stale copies are deleted" || bad "the stale conffiles are left in a cached rootfs"
grep -q 'force-confmiss' "$RUN" \
    && ok "base-files is reinstalled with --force-confmiss to restore them" \
    || bad "no confmiss reinstall, so a cached rootfs keeps modified conffiles"
grep -qE '^if grep -q .C A R D P U T E R' "$RUN" \
    && ok "the restore is guarded, so a pristine rootfs needs no network" \
    || bad "the restore is unguarded and would reinstall base-files on every build"
grep -qF 'rm -f "${ROOTFS_DIR}/etc/issue.cz-monitor"' "$RUN" \
    && ok "the retired /etc/issue.cz-monitor is cleaned out of cached rootfses" \
    || bad "the retired monitor banner path is left behind"

echo
if [ "$fail" = 0 ]; then echo "CZ-BANNER-CONFFILES OK"; else echo "CZ-BANNER-CONFFILES PROBLEM"; exit 1; fi
