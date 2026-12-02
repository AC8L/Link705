#!/usr/bin/env bash
# Create or complete the qFT8 bridge's settings file. Run by install-card.sh:
#
#   bridge-env-update.sh <settings-file> <example-file> <config.json>
#
# - No settings file: it is created from the example.
# - QFT8_CAT_DEVICE empty: it is filled from "cat_device" in config.json, if
#   that has one (the Initialize page saves both). The bridge needs no port:
#   an empty one is not warned about, and a port is used only together with
#   a return-to-receive command (QFT8_RX_COMMAND).
# - A key the example has and the settings file lacks is added with the
#   example's value, with one exception: in a settings file that was there
#   before this run and names a radio port (after the fill from config.json),
#   a radio key it lacks is added with the TX-500MP's former value
#   (QFT8_CAT_BAUD=9600, QFT8_RX_COMMAND=RX; and its sound card and levels).
#   Such a card runs software from before those keys, whose unit sent RX;
#   to that port itself; it must keep doing so. A key that is present, even
#   empty, is left as it is.
# Values that are already set are never changed. Safe to run twice.
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: bridge-env-update.sh <settings-file> <example-file> <config.json>" >&2
  exit 1
fi
env_file="$1"
example="$2"
config="$3"

# The radio keys a card set up before 2026-12-01 had, with the TX-500MP's values.
former() {
  case "$1" in
    QFT8_CAT_BAUD) echo 9600 ;;
    QFT8_RX_COMMAND) echo 'RX;' ;;
    QFT8_SOUND_CARD) echo Device ;;
    QFT8_LEVEL_CONTROL) echo Speaker ;;
    QFT8_CAPTURE_CONTROL) echo Mic ;;
    QFT8_SPEAKER_LEVEL|QFT8_CAPTURE_LEVEL) echo 100% ;;
    *) return 1 ;;
  esac
}

existed=yes
if [[ ! -e "$env_file" ]]; then
  existed=no
  cp "$example" "$env_file"
  echo "created $env_file from the example"
fi

# append <line>: add a line at the end of the settings file. A file whose last
# line has no line break (a hand edit) gets one first, so that the new line
# is never joined to that last line.
append() {
  [[ ! -s "$env_file" || -z "$(tail -c 1 "$env_file")" ]] || printf '\n' >> "$env_file"
  printf '%s\n' "$1" >> "$env_file"
}

# Add keys that a newer example has and this file does not. In a file that
# was already there, the radio keys wait until the port is known.
waiting=()
while IFS= read -r line; do
  key="${line%%=*}"
  if ! grep -q "^${key}=" "$env_file"; then
    if [[ "$existed" == yes ]] && former "$key" >/dev/null; then
      waiting+=("$line")
      continue
    fi
    append "$line"
    echo "added $line to $env_file"
  fi
done < <(grep -E '^[A-Z0-9_]+=' "$example")

current="$(sed -n 's/^QFT8_CAT_DEVICE=//p' "$env_file" | tail -n 1)"
if [[ -z "$current" ]]; then
  cat_device=""
  if [[ -f "$config" ]]; then
    cat_device="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("cat_device", ""))' "$config" 2>/dev/null || true)"
  fi
  if [[ -n "$cat_device" ]]; then
    tmp="$(mktemp)"
    sed "s|^QFT8_CAT_DEVICE=.*|QFT8_CAT_DEVICE=$cat_device|" "$env_file" > "$tmp"
    cat "$tmp" > "$env_file"
    rm -f "$tmp"
    echo "set QFT8_CAT_DEVICE in $env_file to $cat_device"
  fi
fi

# The radio keys a file that was already there lacked: the TX-500MP's former
# values when it names a port, otherwise the example's (empty).
port="$(sed -n 's/^QFT8_CAT_DEVICE=//p' "$env_file" | tail -n 1)"
for line in ${waiting[@]+"${waiting[@]}"}; do
  key="${line%%=*}"
  [[ -z "$port" ]] || line="$key=$(former "$key")"
  append "$line"
  echo "added $line to $env_file"
done
