#!/bin/bash
# Run before every build. Silence = good.
cd "$(dirname "$0")" || exit 1
for d in stage2/05-cardputerzero stage2/06-cpz-features; do
    # 1. install lines pointing at files that don't exist
    grep -hoE 'files/[A-Za-z0-9._@-]+' "$d"/0*-run.sh 2>/dev/null | sort -u | while read -r p; do
        [ -e "$d/$p" ] || echo "MISSING FILE: $d/$p"
    done
    # 2. shell syntax on anything with a shebang
    for f in "$d"/0*-run.sh "$d"/files/*; do
        [ -f "$f" ] || continue
        head -1 "$f" 2>/dev/null | grep -q '^#!' || continue
        head -1 "$f" | grep -q python && continue
        bash -n "$f" 2>/dev/null || echo "SYNTAX ERROR: $f"
    done
done
# 3. files in 06 that never get installed
for f in stage2/06-cpz-features/files/*; do
    n=$(basename "$f")
    # source-only assets: edited on the host, converted at build time
    case "$n" in
        cz-splash.png) continue ;;
    esac
    # The trailing '/' in the class matters: vendored upstream sources live in
    # directories (dji4ghub-src, dji4g-src, cz-recon-src) and are installed file
    # by file as files/<dir>/<file>, so a name followed by '/' IS a reference.
    # Without it all three directories were reported ORPHAN on every run - which
    # is exactly how a real orphan would end up being ignored.
    grep -qE "files/${n}[[:space:]\"'/]" stage2/06-cpz-features/01-run.sh \
        || echo "ORPHAN: $n"
done
