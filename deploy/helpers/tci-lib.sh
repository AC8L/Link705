# tci-lib.sh: what radio and varanny-save share, sourced after card-lib.sh;
# installed as /usr/local/lib/link705/tci-lib.sh. Not a program. Sourcing it
# only defines functions and one list. tci-run and varanny-run (run by their
# units as the user link705, no card opened) and their prechecks source it too,
# for what stands from TCI_RADIO_KEYS on, which needs nothing of card-lib.sh.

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

# The keys that name the radio, in the order radio-config env prints them. The
# launchers take them from there or from a serving file only: what the unit's
# environment has of them (an old tci.env) is never a radio.
TCI_RADIO_KEYS="TCI_RADIO CAT_DRIVER CAT_DEVICE CAT_BAUD HAMLIB_MODEL HAMLIB_DIGU HAMLIB_DIGL TCI_AUDIO_DEVICE TCI_AUDIO_CHANNEL TCI_DEVICE_NAME CAT_PTT"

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

# tci_radio <lib> <file> <radios>: the radio saved in <file>, looked up without
# opening any port by <lib>/radio-config env. Returns its exit: 0 with its
# KEY=VALUE lines in tci_kept, 3 when no radio is saved or it cannot be served,
# anything else a failure (also when it was killed: a stop of the caller).
# When it is not 0, tci_kept is empty and tci_why holds what it said on
# standard error (never part of the lines).
tci_radio() {
  local rc said
  # Standard output goes straight into $said; behind it, after a byte that no
  # line of either has, comes what was said on standard error.
  said=$({ tci_why=$("$1/radio-config" env "$2" --radios "$3" 2>&1 >&3); rc=$?; } 3>&1
    printf '\036%s' "$tci_why"; exit "$rc"); rc=$?
  tci_kept="" tci_why=""
  if [ "$rc" -eq 0 ]; then tci_kept=${said%%$'\036'*}; else tci_why=${said##*$'\036'}; fi
  return "$rc"
}

# tci_radio_there <lib> <file> <radios>: tci_radio for a launcher: a saved
# radio whose port is not there (unplugged) is no radio yet, 3 too.
tci_radio_there() {
  local port
  tci_radio "$@" || return
  port=$(sed -n 's/^CAT_DEVICE=//p' <<<"$tci_kept")
  [ ! -e "$port" ] || return 0
  tci_kept="" tci_why="the port $port is not there"
  return 3
}

# tci_no_radio_record: prints the serving file's record of no radio served:
# every radio key empty. The pages (card-state.py) and tci-run rx read it as
# nothing served.
tci_no_radio_record() {
  printf '%s=\n' $TCI_RADIO_KEYS
}

# tci_ptt_args <python> <pydir> <ptt> <device> <model>: rigctld's (and
# rigctl's) arguments for this PTT method, from link705tci.ptt, in the array
# tci_ptt. An empty method is not understood: the caller says RIG. Returns 1,
# the array empty, when they could not be had.
tci_ptt_args() {
  local out
  tci_ptt=()
  out=$(PYTHONPATH="$2" "$1" -m link705tci.ptt "$3" "$4" "$5") && [ -n "$out" ] || return 1
  mapfile -t tci_ptt <<<"$out"
}

# tci_nap <seconds>: sleep, ended at once by a signal (the caller's trap runs
# when the wait is broken).
tci_nap() {
  local p
  sleep "$1" & p=$!
  wait "$p" 2>/dev/null
  kill "$p" 2>/dev/null
}
