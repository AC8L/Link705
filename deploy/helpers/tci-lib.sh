# tci-lib.sh: what tci-detect and tci-save share, sourced after card-lib.sh;
# installed as /usr/local/lib/link705/tci-lib.sh. Not a program.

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
