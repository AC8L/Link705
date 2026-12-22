# tci-lib.sh: what tci-detect and tci-save share, sourced after card-lib.sh;
# installed as /usr/local/lib/link705/tci-lib.sh. Not a program. Sourcing it
# only defines functions. tci-run and varanny-run (run by their units as the
# user link705, no card opened) source it too, for the last four functions,
# which need nothing of card-lib.sh.

# tci_env_merge <envfile> KEY=VALUE...: print <envfile> with each KEY set to
# its VALUE. A key already there is changed in place (the last one counts, a
# second line of it is dropped), a new one is added at the end; comments and
# every other key stay. Prints the whole new file; nothing is written. A
# missing file counts as empty. Run it before the card is opened.
tci_env_merge() {
  python3 -I -c '
import os, sys
path = sys.argv[1]
want = dict(a.split("=", 1) for a in sys.argv[2:])
lines = open(path).read().split("\n") if os.path.exists(path) else []
if lines and lines[-1] == "":
    lines.pop()
out, done = [], set()
for line in lines:
    key = line.split("=", 1)[0]
    if "=" in line and not line.lstrip().startswith("#") and key in want:
        if key in done:
            continue                      # one line a key: the last would count
        line = key + "=" + want[key]
        done.add(key)
    out.append(line)
out += [k + "=" + v for k, v in want.items() if k not in done]
sys.stdout.write("\n".join(out) + "\n")' "$@"
}

# tci_write <file> <content>: <content> to <file> (0644, the owner of the old
# file kept) through card_open / card_close. Inside an open of the caller's own
# it adds no remount. Returns 0, or 1 with a message when it could not.
tci_write() {
  local f=$1 owner="" r=0
  [ ! -e "$f" ] || owner=$(stat -c '%u:%g' "$f" 2>/dev/null || stat -f '%u:%g' "$f") \
    || { echo "tci: cannot read the owner of $f" >&2; return 1; }
  if card_open && printf '%s' "$2" | write_atomic "$f" 0644 $owner; then :; else
    echo "tci: could not write $f" >&2; r=1
  fi
  card_close || { echo "tci: the card could not be made read-only again" >&2; r=1; }
  return "$r"
}

# tci_export_lines: export the KEY=VALUE lines on stdin (KEY: A-Z, 0-9, _).
# Never run as shell code.
tci_export_lines() {
  local l k
  while IFS= read -r l || [ -n "$l" ]; do
    k=${l%%=*}
    case "$l" in *=*) ;; *) continue ;; esac
    case "$k" in ""|[!A-Z]*|*[!A-Z0-9_]*) continue ;; esac
    export "$k=${l#*=}"
  done
}

# tci_keep <python> <pydir> <envfile> <radios>: the radio to serve, found
# without opening any port by link705tci.detect keep (the saved radio when its
# port is there; under Automatic or a pin, a radio known by its USB name).
# Returns the detector's exit: 0 with its KEY=VALUE lines in tci_kept, 3 for
# no radio; 1 when it failed or was killed (no exit of its own: a stop of the
# caller). python3 -I ignores PYTHONPATH, so <pydir> goes in by hand.
tci_keep() {
  local rc
  tci_kept=$("$1" -I -c 'import sys
sys.path.insert(0, sys.argv.pop(1))
from link705tci.detect import main
sys.exit(main(sys.argv[1:]))' "$2" keep --saved "$3" --radios "$4"; echo "rc=$?")
  rc=${tci_kept##*rc=}
  tci_kept=${tci_kept%rc=*}
  case "$rc" in ""|*[!0-9]*) return 1 ;; esac
  return "$rc"
}

# tci_no_radio_record <pin>: prints the serving file's record of no radio
# served: every radio key empty, TCI_PIN the pin. The pages
# (card-state.py) and tci-run rx read it as nothing served.
tci_no_radio_record() {
  printf 'TCI_RADIO=\nCAT_DRIVER=\nCAT_DEVICE=\nCAT_BAUD=\nHAMLIB_MODEL=\nHAMLIB_DIGU=\nHAMLIB_DIGL=\nTCI_AUDIO_DEVICE=\nTCI_AUDIO_CHANNEL=\nTCI_DEVICE_NAME=\nTCI_PIN=%s\nTCI_FOUND_HOW=\n' "$1"
}

# tci_nap <seconds>: sleep, ended at once by a signal (the caller's trap runs
# when the wait is broken).
tci_nap() {
  local p
  sleep "$1" & p=$!
  wait "$p" 2>/dev/null
  kill "$p" 2>/dev/null
}
