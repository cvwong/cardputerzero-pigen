#!/bin/bash
# Unit test for cz-calc: the expression calculator menu entry (key 6 ->
# System -> Calculator). Pipes expressions into the real script and checks
# results, error recovery, ans chaining, the clean-quit status, and that the
# AST guard refuses to execute Python rather than merely erroring on it.
#
# Run: bash tests/cz-calc.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CALC="$HERE/../stage2/06-cpz-features/files/cz-calc"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
# ck <description> <needle> <haystack>
ck() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1 (wanted '$2', got: $(head -3 <<<"$3" | tr '\n' '|'))" ;; esac; }
ckno() { case "$3" in *"$2"*) bad "$1 (unexpectedly found '$2')" ;; *) ok "$1" ;; esac; }

[ -f "$CALC" ] || { bad "cz-calc not found at $CALC"; exit 1; }

# run <lines...> -> stdout in $out, status in $rc. A trailing q is appended by
# the caller where a clean quit is part of the case; EOF-only cases omit it.
run() { out=$(printf '%s\n' "$@" | "$CALC" 2>&1); rc=$?; }

# ------------------------------------------------------------ arithmetic ----
run '2+3*4' q
ck "precedence: 2+3*4 = 14" "14" "$out"
[ "$rc" = 100 ] && ok "q exits 100 (clean quit, no pause)" || bad "q exits 100 (got $rc)"

run '(1+2)*3.5' q
ck "parentheses and decimals: (1+2)*3.5 = 10.5" "10.5" "$out"

run '7/2' q
ck "true division: 7/2 = 3.5" "3.5" "$out"

run '4/2' q
# With piped stdin the result shares the prompt's line ("> 2"), so strip the
# prompt before demanding an exact line.
if printf '%s\n' "$out" | sed 's/^> //' | grep -qx '2'; then ok "integer-valued float shows as 2, not 2.0"
else bad "integer-valued float shows as 2 (got: $(head -4 <<<"$out" | tr '\n' '|'))"; fi

run '2**10' '7//2' '7%3' q
ck "power: 2**10 = 1024" "1024" "$out"
ck "floor division: 7//2 = 3" "3" "$out"
ck "modulo: 7%3 = 1" "1" "$out"

run '-5+3' q
ck "unary minus: -5+3 = -2" "-2" "$out"

# ------------------------------------------------------------------- ans ----
run '5' 'ans*2' q
ck "ans chains: 5 then ans*2 = 10" "10" "$out"

run 'ans+7' q
ck "ans starts at 0: ans+7 = 7" "7" "$out"

# --------------------------------------------------------- error recovery ---
run '1/0' '2+2' q
ck "division by zero reports an error" "error" "$out"
ck "REPL survives the error: 2+2 = 4" "4" "$out"
[ "$rc" = 100 ] && ok "error path still quits clean" || bad "error path still quits clean (got $rc)"

run '2+' '3*3' q
ck "syntax error reports an error" "error" "$out"
ck "REPL survives a syntax error: 3*3 = 9" "9" "$out"

run 'foo' q
ck "unknown name is an error, not a crash" "error" "$out"

# ------------------------------------------------------------- the guard ----
# The point of the AST walk: these must be REFUSED, and the refusal must not
# have executed anything. The marker file is the proof, not the error text.
run "__import__('os').system('touch $WORK/pwned')" q
ck "call expression refused" "error" "$out"
[ ! -e "$WORK/pwned" ] && ok "injection did not execute (no marker file)" || bad "injection EXECUTED (marker file exists)"

run "open('$WORK/leak', 'w').write('x')" q
ck "open() refused" "error" "$out"
[ ! -e "$WORK/leak" ] && ok "open() did not execute (no file)" || bad "open() EXECUTED (file exists)"

run '().__class__' q
ck "attribute access refused" "error" "$out"

run 'True' q
ckno "bool is not a number" "True" "$(printf '%s\n' "$out" | grep -v error)"

# --------------------------------------------------------------- limits -----
run '9**99999' q
ck "absurd exponent refused instead of hanging" "error" "$out"

run '1e308*10' q
ck "overflow reports out of range" "error" "$out"

# ----------------------------------------------------------- exit paths -----
printf '2+2\n' | "$CALC" >/dev/null 2>&1; rc=$?
[ "$rc" = 100 ] && ok "EOF exits 100" || bad "EOF exits 100 (got $rc)"

run 'EXIT'
[ "$rc" = 100 ] && ok "EXIT (any case) quits" || bad "EXIT (any case) quits (got $rc)"

# ------------------------------------------------------------- banner -------
run q
w=$(printf '%s\n' "$out" | head -2 | awk '{ if (length($0) > m) m = length($0) } END { print m }')
[ "$w" -le 53 ] && ok "banner fits 53 columns (widest $w)" || bad "banner fits 53 columns (widest $w)"

echo
if [ "$fail" = 0 ]; then echo "CALC OK"; else echo "CALC PROBLEM"; exit 1; fi
