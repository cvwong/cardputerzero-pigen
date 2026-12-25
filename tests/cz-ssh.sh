#!/bin/bash
# Unit test for cz-ssh: the SSH client menu entry (key 8 -> Network -> SSH).
# Runs the real script against a stub ssh (CZ_SSH_BIN) that records its argv
# and exits with a controlled status, so no network or remote host is needed.
# The exit-status translation is the load-bearing part: a clean logout must
# become 100 (no pause) while a connection failure must pass through so the
# menu's pause holds its message.
#
# Run: bash tests/cz-ssh.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
WRAP="$HERE/../stage2/06-cpz-features/files/cz-ssh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
ck() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (wanted '$2', got: $(head -3 <<<"$3" | tr '\n' '|'))" ;; esac; }

[ -f "$WRAP" ] || { bad "cz-ssh not found at $WRAP"; exit 1; }

# ------------------------------------------------------------------ stub ----
BIN="$WORK/bin"; mkdir -p "$BIN"
ARGS="$WORK/args"
cat > "$BIN/ssh" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" > "$SSH_ARGS_FILE"
exit "${SSH_STUB_RC:-0}"
EOF
chmod +x "$BIN/ssh"
export SSH_ARGS_FILE="$ARGS"
export CZ_SSH_BIN="$BIN/ssh"

# run <input> [stub-rc] -> stdout in $out, status in $rc; argv lands in $ARGS.
run() { rm -f "$ARGS"; out=$(printf '%s' "$1" | SSH_STUB_RC="${2:-0}" "$WRAP" 2>&1); rc=$?; }
argv() { tr '\n' ' ' < "$ARGS" 2>/dev/null; }

# ------------------------------------------------------------- cancelling ---
run ''
[ "$rc" = 100 ] && ok "blank target exits 100 (back to menu)" || bad "blank target exits 100 (got $rc)"
[ ! -e "$ARGS" ] && ok "blank target never launches ssh" || bad "blank target launched ssh: $(argv)"

printf '' | "$WRAP" >/dev/null 2>&1; rc=$?
[ "$rc" = 100 ] && ok "EOF exits 100" || bad "EOF exits 100 (got $rc)"

# --------------------------------------------------------------- targets ----
run 'user@host
'
[ "$rc" = 100 ] && ok "clean logout maps to 100 (no pause)" || bad "clean logout maps to 100 (got $rc)"
[ "$(argv)" = "user@host " ] && ok "user@host passed through verbatim" || bad "user@host passed through (got: $(argv))"

run 'host:2222
'
[ "$(argv)" = "-p 2222 host " ] && ok "host:port becomes -p 2222 host" || bad "host:port becomes -p 2222 host (got: $(argv))"

run 'fe80::1
'
[ "$(argv)" = "fe80::1 " ] && ok "bare IPv6 literal is not port-split" || bad "bare IPv6 literal is not port-split (got: $(argv))"

run 'user@host:abc
'
[ "$(argv)" = "user@host:abc " ] && ok "non-numeric suffix is not a port" || bad "non-numeric suffix is not a port (got: $(argv))"

# ---------------------------------------------------- failure passthrough ---
run 'user@host
' 255
[ "$rc" = 255 ] && ok "ssh failure (255) passes through for the pause" || bad "ssh failure passes through (got $rc)"

run 'user@host
' 3
[ "$rc" = 3 ] && ok "remote exit status passes through" || bad "remote exit status passes through (got $rc)"

# ------------------------------------------------------- missing binary -----
out=$(printf 'user@host\n' | CZ_SSH_BIN="$WORK/no-such-ssh" "$WRAP" 2>&1); rc=$?
ck "missing ssh says so" "not installed" "$out"
[ "$rc" != 0 ] && [ "$rc" != 100 ] && ok "missing ssh is a failure, not a clean quit" || bad "missing ssh is a failure (got $rc)"

echo
if [ "$fail" = 0 ]; then echo "SSH OK"; else echo "SSH PROBLEM"; exit 1; fi
