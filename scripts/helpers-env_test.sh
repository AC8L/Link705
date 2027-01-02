#!/usr/bin/env bash
# Every helper must work with none of the LINK705_* variables in its
# environment, as it does on the card: sudo resets the environment, and a
# caller may set a variable without exporting it. A helper runs under set -u,
# so a variable it reads without a default of its own stops it with "unbound
# variable".
#
# Two checks:
# - run: each helper's cheapest path (usage, refused input, or wifi scan with
#   a mkdir that fails), with every LINK705_* removed and fakes first on PATH.
#   Only paths that write nothing are run, so nothing outside $tmp is touched.
# - read: in every helper's source, each LINK705_* name it uses has a := or :-
#   default in that file, or is used only after the line that sources
#   card-lib.sh and is one card-lib.sh gives a default to. Helpers whose
#   cheapest path would touch this machine's /run, /etc, /boot or /usr/local
#   (net-choose, card-run, remount, install-card) are checked only this way.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

helpers="$repo/deploy/helpers"
mkdir -p "$tmp/bin"
# Every fake logs its name and arguments to $tmp/calls. mkdir always fails, so
# no default directory (/run/link705) can be made.
fake() { printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; }
for f in systemctl flock mount findmnt sync benchprobe sudo id amixer alsactl; do fake "$f"; done
fake curl 'exit 7'
fake mkdir 'exit 1'
fake nmcli 'case "$*" in *SIGNAL,SSID*) echo "70:HomeWiFi" ;; esac; exit 0'
chmod 0755 "$tmp/bin/"*

# Every LINK705_* name any script uses, and any in this environment.
names=$( { grep -h -o -E 'LINK705_[A-Z_]+' "$helpers"/* "$repo/deploy/remount.sh" "$repo/scripts/install-card.sh" \
    "$repo"/deploy/qft8-bridge-*.sh "$repo/deploy/bridge-name-default.sh" "$repo/deploy/mdns-name.sh"
  env | sed -n 's/^\(LINK705_[A-Z_]*\)=.*/\1/p'; } | LC_ALL=C sort -u)
unset_args=()
for n in $names; do unset_args+=(-u "$n"); done

# bare <expected-exit> <script> <args...>: run with no LINK705_* set; stderr
# in $tmp/err. Fails on "unbound variable" or another exit than expected.
bare() {
  local want=$1 rc; shift
  env "${unset_args[@]}" PATH="$tmp/bin:$PATH" bash "$@" </dev/null >"$tmp/out" 2>"$tmp/err"; rc=$?
  env "${unset_args[@]}" | grep -q '^LINK705_' && fail "setup: a LINK705_ variable is left"
  grep -q 'unbound variable' "$tmp/err" && fail "$(basename "$1") $2: $(cat "$tmp/err")"
  [ "$rc" -eq "$want" ] || fail "$(basename "$1") ${*:2}: exit $rc, not $want: $(cat "$tmp/err")"
  return 0
}

: > "$tmp/calls"
bare 1 "$helpers/wifi.sh" scan
grep -q -x -F "wifi: could not save the list of networks" "$tmp/err" || fail "wifi scan: message: $(cat "$tmp/err")"
grep -q -x 'mkdir -p /run/link705' "$tmp/calls" || fail "wifi scan: the run directory is not /run/link705: $(tr '\n' '|' < "$tmp/calls")"
ok "wifi scan with no LINK705_* set: uses /run/link705 (a mkdir that fails here), no unbound variable"

: > "$tmp/calls"
bare 2 "$helpers/wifi.sh"
bare 2 "$helpers/wifi.sh" forget not-a-uuid
bare 2 "$helpers/wifi.sh" save
bare 2 "$helpers/set-mode.sh" bogus
bare 2 "$helpers/radio-save.sh"
bare 2 "$helpers/radio.sh"
bare 2 "$helpers/radio.sh" save
bare 2 "$helpers/radio.sh" detect bogus
bare 2 "$helpers/bridge-password.sh" bogus
bare 2 "$helpers/bridge-once.sh" bogus
bare 2 "$helpers/qft8-fetch.sh" bogus
bare 2 "$helpers/update.sh" bogus
bare 2 "$helpers/power.sh" bogus
bare 2 "$helpers/find-ports.sh" extra
bare 2 "$helpers/readonly-fstab.sh" "$tmp/no-such-fstab"
bare 2 "$helpers/sound.sh" bogus
bare 2 "$helpers/sound.sh" tx-level 0
bare 2 "$helpers/sound.sh" set 'bad id!'
bare 2 "$helpers/factory-reset.sh"
bare 2 "$helpers/bridge-name.sh"
bare 2 "$helpers/bridge-name.sh" set
bare 2 "$helpers/ssh-login.sh"
bare 2 "$helpers/ssh-login.sh" bogus
bare 2 "$repo/deploy/mdns-name.sh" extra
bare 2 "$helpers/tailscale.sh"
bare 2 "$helpers/tailscale.sh" bogus
bare 2 "$helpers/tailscale.sh" on extra
bare 2 "$helpers/tailscale.sh" reset extra
bare 2 "$helpers/tailscale-bind.sh" bogus
bare 2 "$helpers/tailscale-bind.sh" bridge extra
bare 2 "$helpers/tailscale-watch.sh" bogus
bare 2 "$helpers/factory-reset.sh" reset
bare 2 "$helpers/factory-reset.sh" RESET x
grep -q -E '^(mount|systemctl|flock|benchprobe|nmcli|amixer|alsactl)' "$tmp/calls" && fail "a refused run did something: $(tr '\n' '|' < "$tmp/calls")"
ok "wifi, set-mode, radio-save, radio, bridge-password, bridge-once, qft8-fetch, power, find-ports, readonly-fstab, sound, factory-reset, bridge-name, ssh-login, tailscale, tailscale-bind, tailscale-watch refuse bad input with no LINK705_* set, no unbound variable"

# qft8-fetch check with no network and no run directory: exit 1, its message.
# back with no earlier version on this machine (no /opt/qft8): refused.
: > "$tmp/calls"
bare 1 "$helpers/qft8-fetch.sh" check
grep -q -x -F "qft8-fetch: the latest qFT8 version could not be looked up: is there internet?" "$tmp/err" || fail "qft8-fetch check: message: $(cat "$tmp/err")"
if [ -d /opt/qft8 ]; then
  echo "ok - skipped: qft8-fetch back with no LINK705_* set (this machine has /opt/qft8, which back would read)"
else
  bare 2 "$helpers/qft8-fetch.sh" back
fi
# remove and start-remove, in an empty made-up root (never this machine's own
# paths): refused before anything is opened, with only LINK705_ROOT set.
mkdir -p "$tmp/empty-root"
for a in remove start-remove; do
  env "${unset_args[@]}" LINK705_ROOT="$tmp/empty-root" PATH="$tmp/bin:$PATH" bash "$helpers/qft8-fetch.sh" "$a" </dev/null >"$tmp/out" 2>"$tmp/err"; rc=$?
  grep -q 'unbound variable' "$tmp/err" && fail "qft8-fetch $a: $(cat "$tmp/err")"
  [ "$rc" -eq 2 ] || fail "qft8-fetch $a in an empty root: exit $rc: $(cat "$tmp/err")"
  grep -q -x -F "qft8-fetch: qFT8 is not installed" "$tmp/err" || fail "qft8-fetch $a: message: $(cat "$tmp/err")"
done
[ -z "$(ls -A "$tmp/empty-root")" ] || fail "qft8-fetch remove: something was made in the empty root"
grep -q -E '^(mount|systemctl|flock)' "$tmp/calls" && fail "qft8-fetch check or back did something: $(tr '\n' '|' < "$tmp/calls")"
ok "qft8-fetch check (no network) and back (nothing to go back to) with no LINK705_* set, remove and start-remove (nothing to remove) in an empty made-up root: no unbound variable"

# The bridge's own steps, run by its unit as the user qft8 (no sudo, but the
# same rule): bridge-levels reads /proc/asound under LINK705_ROOT, and
# bridge-radio refuses an unknown step and sends nothing without an RX command.
: > "$tmp/calls"
QFT8_AMIXER="$tmp/bin/amixer" bare 0 "$repo/deploy/qft8-bridge-levels.sh"
bare 2 "$repo/deploy/qft8-bridge-radio.sh" bogus
QFT8_BENCHPROBE="$tmp/bin/benchprobe" QFT8_AMIXER="$tmp/bin/amixer" bare 0 "$repo/deploy/qft8-bridge-radio.sh" rx
grep -q -E '^benchprobe' "$tmp/calls" && fail "bridge-radio rx with no settings sent something: $(tr '\n' '|' < "$tmp/calls")"
bare 0 "$repo/deploy/bridge-name-default.sh"
grep -q -x 'link705' "$tmp/out" || fail "bridge-name-default with no LINK705_* set printed: $(cat "$tmp/out")"
ok "bridge-levels, bridge-radio and bridge-name-default with no LINK705_* set: no unbound variable"

# TCIBridge's helpers: the pages' one refuses an unknown verb, the launcher's
# check finds no program in this machine's /usr/local/bin (a read, nothing
# written), and the ports helper refuses a call without its folder.
: > "$tmp/calls"
bare 2 "$helpers/tcibridge.sh"
bare 2 "$helpers/tcibridge.sh" bogus
if [ -e /usr/local/bin/tci-bridge ]; then
  echo "ok - skipped: tcibridge-run check with no LINK705_* set (this machine has /usr/local/bin/tci-bridge)"
else
  bare 1 "$helpers/tcibridge-run.sh" check
  grep -q -F "TCIBridge's program is missing" "$tmp/err" || fail "tcibridge-run check: message: $(cat "$tmp/err")"
fi
bare 2 "$helpers/tcibridge-ports.sh"
grep -q -E '^(mount|systemctl|flock)' "$tmp/calls" && fail "a TCIBridge helper's refusal did something: $(tr '\n' '|' < "$tmp/calls")"
ok "tcibridge (no verb, an unknown one), tcibridge-run check (no program) and tcibridge-ports (no folder) with no LINK705_* set: no unbound variable, nothing done"

# Hamlib Streaming's helpers: the launcher and the announcer refuse bad input,
# the precheck finds no rigctld under this machine's /usr/local (a read).
: > "$tmp/calls"
bare 2 "$helpers/hamlib-run.sh" bogus
bare 2 "$helpers/hamlib-run.sh" rx extra
bare 2 "$helpers/hamlib-announce.sh"
bare 2 "$helpers/hamlib-announce.sh" bogus
bare 2 "$helpers/hamlib-announce.sh" on
bare 2 "$helpers/hamlib-announce.sh" off
if [ -x /usr/local/lib/link705/hamlib-stream/rigctld ]; then
  echo "ok - skipped: hamlib-precheck with no LINK705_* set (this machine has the second rigctld)"
else
  bare 1 "$helpers/hamlib-precheck.sh"
  grep -q -F "hamlib-stream/rigctld is not installed" "$tmp/err" || fail "hamlib-precheck: message: $(cat "$tmp/err")"
fi
grep -q -E '^(mount|systemctl|flock|benchprobe)' "$tmp/calls" && fail "a Hamlib Streaming helper's refusal did something: $(tr '\n' '|' < "$tmp/calls")"
ok "hamlib-run (an unknown verb), hamlib-announce (no verb, an unknown one, on, off) and hamlib-precheck (not installed) with no LINK705_* set: no unbound variable, nothing done"

# --- read ---
# The names card-lib.sh gives a default to.
lib_defaults=$(sed -n 's/^: "\${\(LINK705_[A-Z_]*\):=.*/\1/p' "$helpers/card-lib.sh")
[ -n "$lib_defaults" ] || fail "setup: card-lib.sh gives no defaults"
# check_source <file>: each LINK705_* name read outside comments has a := or
# :- default in the file, or is one of card-lib's and is used only after the
# line that sources card-lib.sh.
check_source() {
  local f=$1 n first src
  # The code without comment lines.
  sed 's/^[[:space:]]*#.*//' "$f" > "$tmp/code"
  src=$(grep -n -E '^[^#]*(\.|source) .*card-lib\.sh' "$tmp/code" | head -n 1 | cut -d: -f1)
  # Only names that are read ($NAME or ${NAME...}); setting or unsetting one
  # needs no default.
  for n in $(grep -o -E '\$\{?LINK705_[A-Z_]+' "$tmp/code" | tr -d '${' | LC_ALL=C sort -u); do
    grep -q -E "\\\$\\{$n:[-=]" "$tmp/code" && continue
    if [ -n "$src" ] && printf '%s\n' "$lib_defaults" | grep -q -x "$n"; then
      first=$(grep -n -E "\\\$\\{?$n([^A-Z_]|$)" "$tmp/code" | head -n 1 | cut -d: -f1)
      [ -z "$first" ] || [ "$first" -gt "$src" ] && continue
      fail "$(basename "$f"): $n is used on line $first, before card-lib.sh is sourced (line $src), and has no default of its own"
    fi
    fail "$(basename "$f"): $n has no default of its own (:= or :-) and card-lib.sh does not give it one after a source"
  done
}
checked=''
for f in "$helpers"/*.sh "$repo/deploy/remount.sh" "$repo/deploy/qft8-bridge-precheck.sh" \
  "$repo/deploy/qft8-bridge-run.sh" "$repo/deploy/qft8-bridge-levels.sh" "$repo/deploy/qft8-bridge-radio.sh" \
  "$repo/deploy/bridge-name-default.sh" "$repo/deploy/mdns-name.sh" \
  "$repo/scripts/install-card.sh"; do
  check_source "$f"
  checked="$checked $(basename "$f")"
done
ok "every LINK705_* name has a default of its own, or comes from card-lib.sh after it is sourced:$checked"

# card-state.py: os.environ.get (or os.getenv) with a default, or
# os.environ[...] inside a try that catches KeyError. Read from its syntax
# tree, not run.
python3 - "$helpers/card-state.py" > "$tmp/py" <<'EOF' || fail "card-state.py: $(cat "$tmp/py")"
import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
for node in ast.walk(tree):
    for child in ast.iter_child_nodes(node):
        child.parent = node

def ours(n):
    return isinstance(n, ast.Constant) and isinstance(n.value, str) and n.value.startswith("LINK705_")

def is_environ(n):
    return isinstance(n, ast.Attribute) and n.attr == "environ"

def keyerror_caught(n):
    while hasattr(n, "parent"):
        p = n.parent
        if isinstance(p, ast.Try) and n in p.body:
            for h in p.handlers:
                if "KeyError" in ast.dump(h.type or ast.Name("BaseException")):
                    return True
        n = p
    return False

bad, seen = [], 0
for node in ast.walk(tree):
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.args and ours(node.args[0]):
        f = node.func
        if (f.attr == "get" and is_environ(f.value)) or f.attr == "getenv":
            seen += 1
            if len(node.args) < 2:
                bad.append("line %d: %s without a default" % (node.lineno, node.args[0].value))
    if isinstance(node, ast.Subscript) and is_environ(node.value) and ours(node.slice):
        seen += 1
        if not keyerror_caught(node):
            bad.append("line %d: os.environ[%r] outside a try that catches KeyError" % (node.lineno, node.slice.value))
if bad or not seen:
    print("; ".join(bad) or "no LINK705_ read found: the check is out of date")
    sys.exit(1)
EOF
ok "card-state.py reads each LINK705_* with a default (os.environ.get) or catches KeyError"

# net-choose passes its own values on to the helpers it starts.
grep -q -x 'export LINK705_ROOT LINK705_LIB LINK705_RUN' "$helpers/net-choose.sh" ||
  fail "net-choose.sh does not export LINK705_ROOT, LINK705_LIB and LINK705_RUN"
ok "net-choose exports LINK705_ROOT, LINK705_LIB and LINK705_RUN to the helpers it starts"
