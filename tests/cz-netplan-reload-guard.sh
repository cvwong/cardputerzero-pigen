#!/bin/bash
# Test the build-time guard on netplan's unconditional `systemctl daemon-reload`.
#
# NetworkManager forks `netplan` during startup and netplan's CLI then runs
# `systemctl daemon-reload --no-ask-password`. A manager reload suspends
# systemd's whole job queue - measured at 3429/3489/3784/3444 ms over four boots
# of this image - which delays network.target -> systemd-user-sessions ->
# getty@tty1 by the same amount. stage2/02-net-tweaks/01-run.sh patches
# netplan_cli/cli/utils.py so the reload is skipped when the system carries no
# netplan YAML of its own.
#
# The target is a DISTRO file that is not in this repo, so this cannot diff
# against a vendored copy the way cz-dji4ghub.sh does. Instead it extracts the
# patcher out of the run script and takes the pristine text from the patcher's
# own ORIGINAL literal, so no expected text is duplicated here and the fixture
# cannot drift from what the build actually requires. It then exercises the real
# thing: apply, re-apply, refuse a moved target, and run the patched function
# against temporary config directories with subprocess stubbed out.
# Run: bash tests/cz-netplan-reload-guard.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
RUN="$ROOT/stage2/02-net-tweaks/01-run.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail=0
ok()  { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=1; }
[ -r "$RUN" ] || { echo "FAIL: missing $RUN"; exit 1; }

echo "=== the patcher is embedded in the run script ==="
awk "/python3 - \"\\\$NETPLAN_UTILS\" <<'PY'/{f=1;next} f&&/^PY\$/{exit} f" "$RUN" > "$WORK/patcher.py"
n=$(wc -l < "$WORK/patcher.py")
[ "$n" -gt 20 ] && ok "extracted the embedded patcher ($n lines)" \
    || bad "could not extract the patcher from 01-run.sh (got $n lines)"
python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$WORK/patcher.py" \
    && ok "the patcher is valid python" || bad "the patcher does not parse"
grep -q 'NETPLAN_UTILS="${ROOTFS_DIR}/usr/share/netplan/netplan_cli/cli/utils.py"' "$RUN" \
    && ok "it targets netplan_cli/cli/utils.py in the rootfs" \
    || bad "the target path changed - re-check where netplan's python lives"
# The file only exists from stage2 onward (netplan.io arrives with
# network-manager in this sub-stage's own 00-packages), so the patch is
# conditional - but it must still say so rather than fail silently.
grep -q 'if \[ -f "$NETPLAN_UTILS" \]' "$RUN" \
    && ok "the patch is conditional on the file existing" \
    || bad "no existence check: a moved netplan would fail the build or no-op silently"
grep -q 'netplan.io is not installed' "$RUN" \
    && ok "the absent-file branch reports itself" \
    || bad "the absent-file branch is silent"
# Purging the package instead would be the obvious "cleaner" fix and is fatal:
# NetworkManager has a hard DT_NEEDED on libnetplan.so.1. Comment lines are
# stripped first - the explanatory comment above names exactly this, and a plain
# grep flags the prose it is documenting.
grep -vE '^[[:space:]]*#' "$RUN" | grep -qE '(apt-get|dpkg|aptitude)[^|]*(remove|purge)[^|]*netplan' \
    && bad "01-run.sh purges netplan - NetworkManager links libnetplan.so.1 and would not start" \
    || ok "netplan.io is patched, not purged (NM has a hard DT_NEEDED on libnetplan.so.1)"

echo "=== build the fixture from the patcher's own literals ==="
# Executed rather than literal_eval'd: GUARDED is assembled by concatenating the
# MARKER constant into it, so its ast node is a BinOp, not a Constant. Running the
# three assignments in file order resolves MARKER first and keeps the fixture
# tied to what the build really applies.
python3 - "$WORK/patcher.py" "$WORK" <<'PY'
import ast, pathlib, sys
tree = ast.parse(pathlib.Path(sys.argv[1]).read_text())
ns = {}
for node in tree.body:
    if isinstance(node, ast.Assign):
        name = getattr(node.targets[0], "id", "")
        if name in ("MARKER", "ORIGINAL", "GUARDED"):
            exec(compile(ast.Module(body=[node], type_ignores=[]), "<lit>", "exec"), ns)
if "ORIGINAL" not in ns or "GUARDED" not in ns:
    sys.exit("could not evaluate ORIGINAL/GUARDED out of the patcher")
out = pathlib.Path(sys.argv[2])
(out / "pristine.py").write_text(
    "import os\nimport subprocess\n\n\n" + ns["ORIGINAL"] + "\n\n\ndef other():\n    pass\n")
(out / "guarded.txt").write_text(ns["GUARDED"])
PY
[ -s "$WORK/pristine.py" ] && ok "pristine fixture derived from ORIGINAL" \
    || bad "could not derive the fixture - is ORIGINAL still a module-level literal?"
[ -s "$WORK/guarded.txt" ] && ok "guarded text derived from GUARDED" \
    || bad "could not derive GUARDED"
python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$WORK/pristine.py" \
    && ok "the fixture parses as python" || bad "the fixture does not parse"

echo "=== applying the patch ==="
cp "$WORK/pristine.py" "$WORK/target.py"
out=$(python3 "$WORK/patcher.py" "$WORK/target.py" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "patcher exits 0 on the pristine text" || bad "patcher exited $rc: $out"
grep -q 'CZ_NETPLAN_RELOAD_GUARD' "$WORK/target.py" \
    && ok "the marker is present" || bad "no marker - the patch did not land"
m=$(grep -c 'CZ_NETPLAN_RELOAD_GUARD' "$WORK/target.py")
[ "$m" = 1 ] && ok "exactly one marker" || bad "expected 1 marker, found $m"
python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$WORK/target.py" \
    && ok "the patched file parses" || bad "the patch produced invalid python"
grep -qF "subprocess.check_call(['systemctl', 'daemon-reload', '--no-ask-password'])" "$WORK/target.py" \
    && ok "upstream's reload call is still there, only guarded" \
    || bad "the reload call was removed rather than guarded"
grep -qF "def other():" "$WORK/target.py" \
    && ok "the rest of the file is untouched" || bad "the patch disturbed other code"
# The guard must come BEFORE the call, or it guards nothing.
g=$(grep -n 'CZ_NETPLAN_RELOAD_GUARD' "$WORK/target.py" | cut -d: -f1)
c=$(grep -nF "subprocess.check_call(['systemctl'" "$WORK/target.py" | head -1 | cut -d: -f1)
if [ -n "$g" ] && [ -n "$c" ] && [ "$g" -lt "$c" ]; then
    ok "the guard precedes the reload call (line $g < $c)"
else
    bad "ordering wrong (guard ${g:-none}, call ${c:-none})"
fi

echo "=== re-applying is a no-op ==="
before=$(sha256sum "$WORK/target.py" | cut -d' ' -f1)
out=$(python3 "$WORK/patcher.py" "$WORK/target.py" 2>&1); rc=$?
after=$(sha256sum "$WORK/target.py" | cut -d' ' -f1)
[ "$rc" = 0 ] && [ "$before" = "$after" ] \
    && ok "a second run leaves the file byte-identical (cached-rootfs safe)" \
    || bad "re-applying changed the file (rc=$rc) - pi-gen reuses stage rootfs caches"
case "$out" in *already*) ok "it says the guard is already present" ;;
    *) bad "no idempotency message: $out" ;; esac

echo "=== a moved or rewritten target fails the build ==="
sed "s/Reload systemd unit files from disk/Reload systemd unit files/" "$WORK/pristine.py" > "$WORK/moved.py"
out=$(python3 "$WORK/patcher.py" "$WORK/moved.py" 2>&1); rc=$?
[ "$rc" != 0 ] && ok "exits non-zero when the function is not the expected shape" \
    || bad "silently accepted a rewritten target - a netplan upgrade would ship unguarded"
case "$out" in *netplan*) ok "the failure names netplan" ;;
    *) bad "the failure message does not say what to fix: $out" ;; esac
grep -q 'CZ_NETPLAN_RELOAD_GUARD' "$WORK/moved.py" \
    && bad "it patched anyway" || ok "it left the unrecognised file alone"

echo "=== the guard's behaviour, with subprocess stubbed ==="
# Runs the patched function itself, extracted by ast so nothing else in the
# distro file has to import. Reports one line per case for bash to assert.
cases=$(python3 - "$WORK/target.py" "$WORK" <<'PY'
import ast, os, pathlib, sys, tempfile, types
src = pathlib.Path(sys.argv[1]).read_text()
tree = ast.parse(src)
fn = next(n for n in tree.body
          if isinstance(n, ast.FunctionDef) and n.name == "systemctl_daemon_reload")
calls = []
ns = {"os": os, "subprocess": types.SimpleNamespace(
    check_call=lambda *a, **k: calls.append(a))}
exec(compile(ast.Module(body=[fn], type_ignores=[]), "<patched>", "exec"), ns)
do_reload = ns["systemctl_daemon_reload"]
work = pathlib.Path(sys.argv[2])

def case(name, conf):
    calls.clear()
    os.environ["CZ_NETPLAN_CONF_DIR"] = str(conf)
    do_reload()
    print(f"{name}={len(calls)}")
    if calls:
        print(f"{name}_argv={' '.join(calls[0][0])}")

case("empty_dir", tempfile.mkdtemp(dir=work))
d = tempfile.mkdtemp(dir=work); pathlib.Path(d, "50-eth.yaml").write_text("network: {}\n")
case("yaml", d)
d = tempfile.mkdtemp(dir=work); pathlib.Path(d, "50-eth.yml").write_text("network: {}\n")
case("yml", d)
# The distro ships a PLACEHOLDER in /usr/lib/netplan; a non-YAML file must not
# count as configuration, or the guard would never fire anywhere.
d = tempfile.mkdtemp(dir=work)
pathlib.Path(d, "README").write_text("not config\n")
pathlib.Path(d, "PLACEHOLDER").write_text("x\n")
case("non_yaml_only", d)
case("missing_dir", work / "does-not-exist")
PY
)
printf '%s\n' "$cases" | sed 's/^/  /'
# Exact whole-line matches: $cases is newline-separated, so a substring pattern
# padded with spaces would never match anything and every case would look green
# or red for the wrong reason.
have() { printf '%s\n' "$cases" | grep -qxF -- "$1"; }
flat() { printf '%s\n' "$cases" | tr '\n' ' '; }
for c in "empty_dir=0" "non_yaml_only=0" "missing_dir=0"; do
    have "$c" && ok "no reload when ${c%%=*} - upstream's behaviour is skipped only without config" \
              || bad "expected '$c' (reload skipped), got: $(flat)"
done
for c in "yaml=1" "yml=1"; do
    have "$c" && ok "reload still happens with a ${c%%=*} present - a configured system is untouched" \
              || bad "expected '$c' (reload kept), got: $(flat)"
done
have "yaml_argv=systemctl daemon-reload --no-ask-password" \
    && ok "the surviving call is upstream's exact argv, unreshaped by the patch" \
    || bad "the guarded call's argv changed: $(flat)"

echo
if [ "$fail" = 0 ]; then echo "NETPLAN RELOAD GUARD OK"; else echo "NETPLAN RELOAD GUARD PROBLEM"; exit 1; fi
