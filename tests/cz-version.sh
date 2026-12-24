#!/bin/bash
# Tests for the release version: the tracked VERSION file, the %v substitution
# in build.sh, and the two surfaces it reaches (the .info beside the artifact
# and /etc/cz/version on the device).
#
# The version cannot live in `config` - that file is gitignored, so it would not
# travel with the repo and every build machine would drift. It also must not
# reach WORK_DIR, or every bump would discard pi-gen's stage caches.
# tests/cz-image-naming.sh covers the resulting filename; this covers the wiring.
# Run: bash tests/cz-version.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$HERE/.."
BUILD="$REPO/build.sh"
FEAT="$REPO/stage2/06-cpz-features/01-run.sh"
FINALISE="$REPO/export-image/05-finalise/01-run.sh"

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }

echo "=== the VERSION file ==="
( cd "$REPO" && git ls-files --error-unmatch VERSION >/dev/null 2>&1 ) \
    && ok "VERSION is tracked by git (config is gitignored, so it could not live there)" \
    || bad "VERSION is not tracked - the version would not travel with the repo"
V=$(tr -d '[:space:]' < "$REPO/VERSION" 2>/dev/null)
case "$V" in
    ''|*[!0-9.]*) bad "VERSION is not numeric: '$V'" ;;
    *)  if printf '%s' "$V" | grep -qE '^[0-9]+\.[0-9]+$'; then
            ok "VERSION is MAJOR.MINOR: $V"
        else
            bad "VERSION '$V' is not MAJOR.MINOR - build.sh would refuse to build"
        fi ;;
esac
[ "$(grep -c . "$REPO/VERSION")" = 1 ] \
    && ok "VERSION is a single line, so \`cat\` on the device gives a bare number" \
    || bad "VERSION has $(grep -c . "$REPO/VERSION") non-empty lines"

echo "=== build.sh reads, validates and substitutes it ==="
grep -qF 'export CZ_VERSION=' "$BUILD" && ok "build.sh exports CZ_VERSION" \
    || bad "build.sh does not export CZ_VERSION"
grep -qF 'grep -qE '"'"'^[0-9]+\.[0-9]+$'"'"'' "$BUILD" \
    && ok "build.sh rejects anything that is not MAJOR.MINOR" \
    || bad "build.sh has no format guard - a typo would silently name the image"
grep -qF 'IMG_NAME="${IMG_NAME//\%v/$CZ_VERSION}"' "$BUILD" \
    && ok "build.sh resolves %v inside IMG_NAME" \
    || bad "build.sh never substitutes %v"
grep -qF 'IMG_NAME='"'"'cardputerzero-%v-console'"'"'' "$REPO/config.example" \
    && ok "config.example carries the %v placeholder" \
    || bad "config.example has no %v placeholder - the version would never appear"
grep -qF 'docs/VERSIONING.md' "$REPO/config.example" \
    && ok "config.example points at the bump rule" \
    || bad "config.example does not reference docs/VERSIONING.md"

# The cache name must be derived from the TEMPLATE. Resolving IMG_NAME first
# would bake the version into WORK_DIR and every bump would start a full
# debootstrap rebuild - the exact cost this design avoids.
WL=$(grep -n '^WORK_NAME="\${IMG_NAME//\\%v/}"' "$BUILD" | head -1 | cut -d: -f1)
RL=$(grep -n '^IMG_NAME="\${IMG_NAME//\\%v/\$CZ_VERSION}"' "$BUILD" | head -1 | cut -d: -f1)
if [ -n "$WL" ] && [ -n "$RL" ] && [ "$WL" -lt "$RL" ]; then
    ok "WORK_NAME is derived at line $WL, before IMG_NAME is resolved at $RL"
else
    bad "ordering wrong (WORK_NAME at ${WL:-none}, resolve at ${RL:-none}): the cache would follow the version"
fi
grep -qF 'WORK_NAME="${WORK_NAME//--/-}"' "$BUILD" \
    && ok "the dash the placeholder leaves is squeezed out of WORK_NAME" \
    || bad "WORK_NAME would keep a double dash"

echo "=== the version reaches the device and the .info ==="
grep -qF '${ROOTFS_DIR}/etc/cz/version' "$FEAT" \
    && ok "the stage writes /etc/cz/version into the rootfs" \
    || bad "nothing installs /etc/cz/version"
grep -qF 'printf '"'"'%s\n'"'"' "${CZ_VERSION}" > "${ROOTFS_DIR}/etc/cz/version"' "$FEAT" \
    && ok "/etc/cz/version holds the bare version, so \`cat\` is parseable" \
    || bad "/etc/cz/version is not written as a bare version line"
grep -qF 'chmod 0644 "${ROOTFS_DIR}/etc/cz/version"' "$FEAT" \
    && ok "/etc/cz/version is world-readable (0644)" \
    || bad "/etc/cz/version mode is not pinned to 0644"
grep -qF 'printf '"'"'CardputerZero version: %s\n'"'"' "$CZ_VERSION" >> "$INFO_FILE"' "$FINALISE" \
    && ok "the .info beside the artifact carries the version" \
    || bad "the .info has no version line"
# Both surfaces must fail loudly rather than write an empty version if build.sh
# ever stops exporting CZ_VERSION.
for f in "$FEAT" "$FINALISE"; do
    label="$(basename "$(dirname "$f")")/$(basename "$f")"
    grep -qF 'CZ_VERSION:?CZ_VERSION is not set' "$f" \
        && ok "$label guards against an unset CZ_VERSION" \
        || bad "$label would write an empty version instead of failing"
done

echo "=== the bump rule is written down ==="
DOC="$REPO/docs/VERSIONING.md"
if [ -f "$DOC" ]; then
    ok "docs/VERSIONING.md exists"
    # Anchored on the rule headings, not a bare word: "MAJOR.MINOR" appears
    # elsewhere in the doc, so a case-insensitive grep for "major" still matched
    # after the whole major-bump rule was deleted.
    grep -qE '^\*\*Minor' "$DOC" && grep -qE '^\*\*Major' "$DOC" \
        && ok "it states a rule for each of the minor and the major bump" \
        || bad "the doc lost one of its bump rules"
    grep -qiE 'removing or renaming' "$DOC" \
        && ok "it names a concrete major-bump trigger, not just an adjective" \
        || bad "the doc gives no concrete criterion for a major bump"
    grep -qF 'WORK_DIR' "$DOC" \
        && ok "it records why the build cache ignores the version" \
        || bad "the doc does not explain the version-independent cache"
else
    bad "docs/VERSIONING.md is missing but config.example points at it"
fi

echo "=== no live reference to the retired v5 name ==="
# Comments legitimately keep the old name as a record (build.sh's collision
# note, cz-image-naming.sh's header), so strip them before asserting. docs/ is
# excluded wholesale: those are dated verification records that must keep naming
# the exact artifact they checked. This file is excluded too, because its own
# grep pattern and PASS message contain the literal - a self-match that only
# appeared once the test became tracked, since git grep searches tracked files.
stale=$( cd "$REPO" && git grep -n 'cardputerzero-v5-console' -- . \
           ':(exclude)docs/*' ':(exclude)tests/cz-version.sh' \
         | grep -vE ':[0-9]+:[[:space:]]*#' | grep -vE '^[^:]+:[0-9]+:#' || true )
if [ -z "$stale" ]; then
    ok "outside docs/, only comments mention the retired v5 name"
else
    bad "live references to the retired name remain:"
    printf '%s\n' "$stale" | head -5 | sed 's/^/      /'
fi

echo
if [ "$fail" = 0 ]; then echo "CZ-VERSION OK"; else echo "CZ-VERSION PROBLEM"; exit 1; fi
