#!/usr/bin/env bash
# Tests for the programs Varanny starts and the unit's precheck:
# deploy/helpers/varanny-modem.sh (XARA's command line for each kind of
# radio, after rig control answers; the drive, and how far above 0 dB the
# radio's profile lets it go; one T 0 to the rig control whenever XARA
# has ended), varanny-cat.sh (rigctld or the card's
# own rig control, then the radio returned to receive) and
# varanny-precheck.sh (what Varanny is not started without).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
helpers="$here/../deploy/helpers"
tmp="$(mktemp -d)"; trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
log() { tr '\n' '|' < "$tmp/log"; }
free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

mkdir -p "$tmp/bin" "$tmp/lib" "$tmp/py/link705tci"

# --- varanny-modem

# XARA: logs how it was run and its pid; ends at once, unless $tmp/xara-mode
# says fail (it ends with 3) or hang (it runs until TERM, which it logs).
cat > "$tmp/bin/xara" <<EOF
#!/usr/bin/env bash
echo "xara \$* ALSA=\${ALSA_CONFIG_PATH:-none}" >> "$tmp/log"
echo \$\$ > "$tmp/xara-pid"
case "\$(cat "$tmp/xara-mode" 2>/dev/null)" in
  fail) exit 3 ;;
  hang) trap 'echo "xara TERM" >> "$tmp/log"; exit 0' TERM; while :; do sleep 0.1; done ;;
esac
EOF
chmod 0755 "$tmp/bin/xara"
# rig_control PORT talk|silent: a stand-in rig control on 127.0.0.1:PORT.
# talk: every line a client sends goes to $tmp/rig-lines and is answered
# RPRT 0. silent: it takes connections and never reads or answers.
rig_control() {
  python3 -c 'import socket, sys, threading
log, silent, held = sys.argv[2], sys.argv[3] == "silent", []
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(50)
def serve(c):
    for line in c.makefile("rb"):
        with open(log, "a") as o:
            o.write(line.decode())
        c.sendall(b"RPRT 0\n")
    c.close()
while True:
    c, _ = s.accept()
    if silent:
        held.append(c)
    else:
        threading.Thread(target=serve, args=(c,), daemon=True).start()' "$1" "$tmp/rig-lines" "$2" &
  for _ in $(seq 1 50); do (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null && break; sleep 0.1; done
}
rp=$(free_port)
rig_control "$rp" talk; listener=$!
# rig_lines: what clients sent the rig control, one line each, joined with |.
rig_lines() { for _ in $(seq 1 20); do [ -s "$tmp/rig-lines" ] && break; sleep 0.05; done; tr '\n' '|' < "$tmp/rig-lines" 2>/dev/null; }

usb='CAT_DRIVER=hamlib TCI_AUDIO_DEVICE=plughw:CARD=Transceiver,DEV=0 TCI_AUDIO_CHANNEL='
hat='CAT_DRIVER=lab599 TCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0'
# modem KEY=VALUE...: varanny-modem with the settings of a card and these.
modem() { : > "$tmp/log"; : > "$tmp/rig-lines"; env -i PATH="$PATH" XARA_BIN="$tmp/bin/xara" VARANNY_KEYING_DIR="$tmp/no-keying" \
  VARANNY_CALL=AC8L XARA_HF_BANDWIDTH=2300 VARA_PORT=8300 VARANNY_RIG_PORT="$rp" XARA_DRIVE_DB= XARA_REGISTERED=no \
  "$@" bash "$helpers/varanny-modem.sh" hf >"$tmp/out" 2>"$tmp/err"; }
# modem_bg KEY=VALUE...: the same, in the background; its pid in $mp.
modem_bg() { : > "$tmp/log"; : > "$tmp/rig-lines"; env -i PATH="$PATH" XARA_BIN="$tmp/bin/xara" VARANNY_KEYING_DIR="$tmp/no-keying" \
  VARANNY_CALL=AC8L XARA_HF_BANDWIDTH=2300 VARA_PORT=8300 VARANNY_RIG_PORT="$rp" XARA_DRIVE_DB= XARA_REGISTERED=no \
  "$@" bash "$helpers/varanny-modem.sh" hf >"$tmp/out" 2>"$tmp/err" & mp=$!; }
base="--call AC8L --hf 2300 --audio alsa"
tail_args="--radio --ptt rigctld:127.0.0.1:$rp --addr 0.0.0.0 --port 8300 --kiss-port off --ui-addr 0.0.0.0 --ui-port 8085"
asound=/usr/share/alsa/alsa.conf:/usr/local/share/link705/varanny-asound.conf

modem $usb || fail "modem, USB: exit $?: $(cat "$tmp/err")"
[ "$(log)" = "xara $base --capture plughw:CARD=Transceiver,DEV=0 --playback plughw:CARD=Transceiver,DEV=0 $tail_args ALSA=none|" ] || fail "modem, USB: $(log)"
modem $hat TCI_AUDIO_CHANNEL=left || fail "modem, left: exit $?"
[ "$(log)" = "xara $base --capture link705_radio_a --playback link705_radio_a $tail_args ALSA=$asound|" ] || fail "modem, left: $(log)"
modem $hat TCI_AUDIO_CHANNEL=right || fail "modem, right: exit $?"
[ "$(log)" = "xara $base --capture link705_radio_b --playback link705_radio_b $tail_args ALSA=$asound|" ] || fail "modem, right: $(log)"
ok "modem: XARA's exact command line; a USB radio's own sound card, the hat's Radio A and Radio B through the card's ALSA file"

# What a card has: none of LINK705_SHARE and XARA_AUDIO set. The command line
# and ALSA_CONFIG_PATH in full.
card_line="xara --call AC8L --hf 2300 --audio alsa --capture link705_radio_a --playback link705_radio_a --radio --ptt rigctld:127.0.0.1:$rp --addr 0.0.0.0 --port 8300 --kiss-port off --ui-addr 0.0.0.0 --ui-port 8085 ALSA=/usr/share/alsa/alsa.conf:/usr/local/share/link705/varanny-asound.conf|"
modem $hat TCI_AUDIO_CHANNEL=left || fail "modem, the card's line: exit $?: $(cat "$tmp/err")"
[ "$(log)" = "$card_line" ] || fail "modem, the card's line: $(log)"
modem $hat TCI_AUDIO_CHANNEL=left XARA_AUDIO= LINK705_SHARE= || fail "modem, empty names: exit $?"
[ "$(log)" = "$card_line" ] || fail "modem, empty names: $(log)"
ok "modem: with none of the new names set the command line and ALSA_CONFIG_PATH are the card's"

modem $hat TCI_AUDIO_CHANNEL=right LINK705_SHARE="$tmp/share" XARA_AUDIO=coreaudio || fail "modem, share and coreaudio: exit $?: $(cat "$tmp/err")"
[ "$(log)" = "xara --call AC8L --hf 2300 --audio coreaudio --capture link705_radio_b --playback link705_radio_b $tail_args ALSA=/usr/share/alsa/alsa.conf:$tmp/share/varanny-asound.conf|" ] || fail "modem, share and coreaudio: $(log)"
modem $usb XARA_AUDIO=alsa || fail "modem, alsa: exit $?"
case "$(log)" in "xara $base --capture "*" ALSA=none|") ;; *) fail "modem, XARA_AUDIO=alsa: $(log)" ;; esac
ok "modem: LINK705_SHARE gives varanny-asound.conf's folder; XARA_AUDIO=coreaudio is passed to XARA"

for v in pulse ALSA "alsa --radio" "core audio"; do
  modem $usb "XARA_AUDIO=$v"; rc=$?
  [ "$rc" -eq 1 ] || fail "modem, XARA_AUDIO='$v': exit $rc, not 1"
  [ ! -s "$tmp/log" ] || fail "modem, XARA_AUDIO='$v': XARA was started: $(log)"
  [ ! -s "$tmp/rig-lines" ] || fail "modem, XARA_AUDIO='$v': the rig control got '$(rig_lines)'"
  [ "$(wc -l < "$tmp/err" | tr -d ' ')" -eq 1 ] && grep -q 'XARA_AUDIO.*XARA not started' "$tmp/err" || fail "modem, XARA_AUDIO='$v': message is: $(cat "$tmp/err")"
done
ok "modem: an unknown XARA_AUDIO is refused, XARA not started"

modem $usb XARA_REGISTERED=no || fail "modem, registered=no: exit $?"
grep -q -- '--registered' "$tmp/log" && fail "modem, registered=no: $(log)"
for v in "" yes; do
  modem $usb XARA_REGISTERED="$v" || fail "modem, registered=$v: exit $?"
  case "$(log)" in *"--ui-port 8085 --registered ALSA"*) ;; *) fail "modem, registered='$v': $(log)" ;; esac
done
modem $usb XARA_DRIVE_DB=-10 || fail "modem, drive: exit $?"
case "$(log)" in *"--ui-port 8085 --drive-db -10 ALSA"*) ;; *) fail "modem, drive: $(log)" ;; esac
grep -q -- '--hf-keying-dir' "$tmp/log" && fail "modem, no keying dir: $(log)"
mkdir -p "$tmp/keying"
modem $usb VARANNY_KEYING_DIR="$tmp/keying" || fail "modem, keying dir: exit $?"
case "$(log)" in *"--ui-port 8085 --hf-keying-dir $tmp/keying ALSA"*) ;; *) fail "modem, keying dir: $(log)" ;; esac
modem $usb XARA_DRIVE_DB=-3 XARA_REGISTERED=yes VARANNY_KEYING_DIR="$tmp/keying" XARA_HF_BANDWIDTH=500 VARA_PORT=9300 || fail "modem, all: exit $?"
case "$(log)" in *"--hf 500 "*"--port 9300 --kiss-port off --ui-addr 0.0.0.0 --ui-port 8085 --drive-db -3 --registered --hf-keying-dir $tmp/keying ALSA"*) ;; *) fail "modem, all: $(log)" ;; esac
ok "modem: --registered unless the setting is no, --drive-db when set, --hf-keying-dir only when the directory exists; bandwidth and port from the settings"

# The drive: XARA_DRIVE_DB of the settings, else of the radio's profile; above
# 0 dB only as far as the profile's XARA_DRIVE_MAX_DB goes (XARA's
# --drive-max-db, the card's patch for the QMX+), so a radio whose profile
# has none is never driven above 0. The profiles are the card's own.
mkdir -p "$tmp/radios"; cp "$here/../deploy/radios/"*.model "$tmp/radios/"
printf 'NAME=Quiet\nXARA_DRIVE_DB=-8\n' > "$tmp/radios/quiet.model"
printf 'NAME=Loud\nXARA_DRIVE_DB=4\nXARA_DRIVE_MAX_DB=40\n' > "$tmp/radios/loud.model"
printf 'NAME=Odd\nXARA_DRIVE_DB=much\nXARA_DRIVE_MAX_DB=12\n' > "$tmp/radios/odd.model"
qmx="$usb TCI_RADIO=qmx TCI_RADIOS=$tmp/radios"
tx="$hat TCI_AUDIO_CHANNEL=right TCI_RADIO=tx500mp TCI_RADIOS=$tmp/radios"
other="$usb TCI_RADIOS=$tmp/radios"
# drive_args: what XARA was given after --ui-port 8085.
drive_args() { sed -n 's/.*--ui-port 8085\(.*\) ALSA=.*/\1/p' "$tmp/log"; }
# drives WHAT WANT KEY=VALUE...: the modem starts XARA with WANT for a drive.
drives() {
  local what=$1 want=$2; shift 2
  modem "$@" || fail "modem, drive, $what: exit $?: $(cat "$tmp/err")"
  [ "$(drive_args)" = "$want" ] || fail "modem, drive, $what: XARA got '$(drive_args)', not '$want'"
}
drives "the QMX+, nothing set" " --drive-max-db 12 --drive-db 4" $qmx
drives "the QMX+, 8 set" " --drive-max-db 12 --drive-db 8" $qmx XARA_DRIVE_DB=8
drives "the QMX+, 12 set" " --drive-max-db 12 --drive-db 12" $qmx XARA_DRIVE_DB=12
drives "the QMX+, 2.5 set" " --drive-max-db 12 --drive-db 2.5" $qmx XARA_DRIVE_DB=2.5
drives "the QMX+, 0 set" " --drive-db 0" $qmx XARA_DRIVE_DB=0
drives "the QMX+, -10 set" " --drive-db -10" $qmx XARA_DRIVE_DB=-10
ok "modem: the QMX+ gets its profile's drive (4 dB, --drive-max-db 12); a drive set by hand wins, and 0 or less is given without --drive-max-db"
drives "the TX-500MP, nothing set" "" $tx
drives "the TX-500MP, -3 set" " --drive-db -3" $tx XARA_DRIVE_DB=-3
drives "a profile with a drive and no most" " --drive-db -8" $other TCI_RADIO=quiet
drives "no profile, nothing set" "" $other TCI_RADIO=none
drives "no radio id, -6 set" " --drive-db -6" $other XARA_DRIVE_DB=-6
ok "modem: the TX-500MP's command line has no drive unless one is set; a profile's drive of 0 or less is used as it is"
# refuses WHAT KEY=VALUE...: exit 1 with one line, XARA never started and
# nothing sent to the rig control.
refuses() {
  local what=$1 rc; shift
  modem "$@"; rc=$?
  [ "$rc" -eq 1 ] || fail "modem, drive, $what: exit $rc, not 1"
  [ ! -s "$tmp/log" ] || fail "modem, drive, $what: XARA was started: $(log)"
  [ ! -s "$tmp/rig-lines" ] || fail "modem, drive, $what: the rig control got '$(rig_lines)'"
  [ "$(wc -l < "$tmp/err" | tr -d ' ')" -eq 1 ] && grep -q 'XARA not started' "$tmp/err" || fail "modem, drive, $what: message is: $(cat "$tmp/err")"
}
refuses "the TX-500MP, 4 set" $tx XARA_DRIVE_DB=4
grep -q 'Lab599 TX-500MP' "$tmp/err" && grep -q '0 dB at most' "$tmp/err" || fail "modem, drive, the TX-500MP: message is: $(cat "$tmp/err")"
refuses "the TX-500MP, 0.5 set" $tx XARA_DRIVE_DB=0.5
refuses "the QMX+, 13 set" $qmx XARA_DRIVE_DB=13
grep -q '12 dB at most' "$tmp/err" || fail "modem, drive, the QMX+ at 13: message is: $(cat "$tmp/err")"
refuses "the QMX+, 12.5 set" $qmx XARA_DRIVE_DB=12.5
refuses "no profile, 4 set" $other TCI_RADIO=none XARA_DRIVE_DB=4
refuses "no radio id, 4 set" $other XARA_DRIVE_DB=4
refuses "a radio id that is no file name, 4 set" $other TCI_RADIO=../radios/qmx XARA_DRIVE_DB=4
refuses "a profile whose most is not 0 to 12" $other TCI_RADIO=loud
refuses "a profile whose drive is no number" $other TCI_RADIO=odd
ok "modem: a drive above what the radio's profile allows is refused (the TX-500MP: above 0; the QMX+: above 12), XARA not started"
for v in loud +4 4dB 1e1 - 100 .5 "4 --registered" "-"; do
  refuses "'$v' set" $qmx "XARA_DRIVE_DB=$v"
done
grep -q 'not a number' "$tmp/err" || fail "modem, drive, no number: message is: $(cat "$tmp/err")"
ok "modem: a drive that is not a plain number of dB is refused, XARA not started"

# XARA's own web page, on every address, to look at only: never --ui-control
# (whoever has that page could key the radio) nor a token.
modem $usb XARA_UI_PORT=9085 || fail "modem, ui port: exit $?"
case "$(log)" in *" --ui-addr 0.0.0.0 --ui-port 9085 ALSA"*) ;; *) fail "modem, ui port: $(log)" ;; esac
modem $usb XARA_REGISTERED=yes XARA_DRIVE_DB=-3 || fail "modem, ui: exit $?"
grep -qE -- '--ui-(control|token)' "$tmp/log" && fail "modem, ui: $(log)"
ok "modem: XARA's web page is on, at XARA_UI_PORT (8085 when not set), without its controls"

# Whenever XARA has ended, the radio is told to receive: one T 0 to the rig
# control, nothing else, and the helper's exit is XARA's.
modem $usb; rc=$?
[ "$rc" -eq 0 ] || fail "modem, XARA ends: exit $rc"
[ "$(rig_lines)" = "T 0|" ] || fail "modem, XARA ends: the rig control got '$(rig_lines)', not one T 0"
echo fail > "$tmp/xara-mode"
modem $usb; rc=$?
[ "$rc" -eq 3 ] || fail "modem, XARA ends with 3: exit $rc"
[ "$(rig_lines)" = "T 0|" ] || fail "modem, XARA ends with 3: the rig control got '$(rig_lines)'"
ok "modem: XARA ending by itself (0 or 3) is followed by exactly one T 0 to the rig control; the exit is XARA's"

# until_file FILE: wait for FILE to have something in it.
until_file() { for _ in $(seq 1 50); do [ -s "$1" ] && return 0; sleep 0.1; done; return 1; }
echo hang > "$tmp/xara-mode"; rm -f "$tmp/xara-pid"
modem_bg $usb
until_file "$tmp/xara-pid" || fail "modem, KILL: XARA not started: $(cat "$tmp/err")"
kill -KILL "$(cat "$tmp/xara-pid")"
wait "$mp"; rc=$?
[ "$rc" -eq 137 ] || fail "modem, XARA killed with KILL: exit $rc, not 137"
[ "$(rig_lines)" = "T 0|" ] || fail "modem, XARA killed with KILL: the rig control got '$(rig_lines)'"
ok "modem: XARA killed with KILL is followed by exactly one T 0; exit 137"

for sig in TERM:143 HUP:129; do
  rm -f "$tmp/xara-pid"
  modem_bg $usb
  until_file "$tmp/xara-pid" || fail "modem, ${sig%%:*}: XARA not started: $(cat "$tmp/err")"
  kill -"${sig%%:*}" "$mp"
  wait "$mp"; rc=$?
  [ "$rc" -eq "${sig##*:}" ] || fail "modem, ${sig%%:*} to the helper: exit $rc, not ${sig##*:}"
  grep -q '^xara TERM$' "$tmp/log" || fail "modem, ${sig%%:*} to the helper: not passed on to XARA: $(log)"
  [ "$(rig_lines)" = "T 0|" ] || fail "modem, ${sig%%:*} to the helper: the rig control got '$(rig_lines)'"
done
rm -f "$tmp/xara-mode"
ok "modem: TERM or HUP to the helper is passed on to XARA as TERM, then exactly one T 0; exit 143 or 129"

# A rig control that takes the connection and never answers holds the helper
# no longer than the T 0's time limit (about 2 s).
qp=$(free_port)
rig_control "$qp" silent; silent=$!
t0=$(python3 -c 'import time; print(time.time())')
modem $usb VARANNY_RIG_PORT="$qp"; rc=$?
took=$(python3 -c 'import sys, time; print(round(time.time() - float(sys.argv[1]), 1))' "$t0")
kill "$silent" 2>/dev/null; wait "$silent" 2>/dev/null
[ "$rc" -eq 0 ] || fail "modem, rig control silent after XARA: exit $rc"
python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) < 4 else 1)' "$took" || fail "modem, rig control silent after XARA: the helper took $took s"
ok "modem: a rig control that never answers the T 0 holds the helper less than 4 s; the exit is still XARA's"

for k in VARANNY_CALL TCI_AUDIO_DEVICE CAT_DRIVER; do
  modem $usb "$k=" && fail "modem, no $k: exit 0"
  [ -s "$tmp/log" ] && fail "modem, no $k: XARA run: $(log)"
  [ "$(wc -l < "$tmp/err")" -eq 1 ] || fail "modem, no $k: not one line: $(cat "$tmp/err")"
  case "$k" in VARANNY_CALL) where="enter it on the Varanny tab" ;; *) where="press Detect on the Radio tab" ;; esac
  grep -q ": $where\$" "$tmp/err" || fail "modem, no $k: message is: $(cat "$tmp/err")"
done
nobody=$(free_port)
modem $usb VARANNY_RIG_PORT="$nobody" VARANNY_RIG_TRIES=2 && fail "modem, rig control silent: exit 0"
[ -s "$tmp/log" ] && fail "modem, rig control silent: XARA run: $(log)"
grep -q "$nobody" "$tmp/err" || fail "modem, rig control silent: $(cat "$tmp/err")"
kill "$listener" 2>/dev/null
ok "modem: no callsign, sound device or radio, or rig control never answering: exit 1, XARA not run"

# --- varanny-cat

# The rig control program (rigctld, or python3 -m link705tci.rigctld): logs
# how it was started and a TERM; ends by itself with 5 when $tmp/cat-ends
# exists.
for p in rigctld python3; do
  cat > "$tmp/bin/$p" <<EOF
#!/usr/bin/env bash
# The radio's status file, as the rig control keeps it: noted here is whether
# one was there already; written now and once more on TERM.
status=\${TCI_RIG_STATUS:-}
[ -e "\$status" ] && was=there || was=none
echo "start \$was" >> "$tmp/rig-status-seen"
[ -z "\$status" ] || echo connected > "\$status"
echo "$p \$* PYTHONPATH=\${PYTHONPATH:-}" >> "$tmp/log"
trap 'echo "$p TERM" >> "$tmp/log"; [ -z "\$status" ] || echo connected > "\$status"; exit 0' TERM
[ -e "$tmp/cat-ends" ] && { sleep 0.2; exit 5; }
while :; do sleep 0.1; done
EOF
  chmod 0755 "$tmp/bin/$p"
done
cat > "$tmp/lib/varanny-run" <<EOF
#!/bin/sh
echo "varanny-run \$*" >> "$tmp/log"
[ -e "\${TCI_RIG_STATUS:-}" ] && was=there || was=none
echo "rx \$was" >> "$tmp/rig-status-seen"
[ -e "$tmp/next-cat" ] && echo connected > "\$TCI_RIG_STATUS"
exit \$(cat "$tmp/rx-exit" 2>/dev/null || echo 0)
EOF
chmod 0755 "$tmp/lib/varanny-run"
qmx='CAT_DRIVER=hamlib HAMLIB_MODEL=2057 CAT_DEVICE=/dev/serial/by-id/usb-QMX CAT_BAUD=115200'
tx='CAT_DRIVER=lab599 CAT_DEVICE=/dev/serial/by-id/usb-tx CAT_BAUD=9600'
# The rig control's port: one nobody holds, so that the check for a port
# already held lets the program start.
catport=$(free_port)
cat_start() { : > "$tmp/log"; env -i PATH="$PATH" TCI_RIGCTLD="$tmp/bin/rigctld" TCI_PYTHON="$tmp/bin/python3" \
  TCI_PYDIR="$tmp/py" LINK705_LIB="$tmp/lib" VARANNY_RIG_PORT="$catport" "$@" \
  bash "$helpers/varanny-cat.sh" run >"$tmp/out" 2>"$tmp/err" & cp=$!; }
until_log() { for _ in $(seq 1 50); do grep -q "$1" "$tmp/log" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
cat_finish() {
  for _ in $(seq 1 60); do kill -0 "$cp" 2>/dev/null || { wait "$cp"; return; }; sleep 0.1; done
  pkill -KILL -P "$cp" 2>/dev/null; kill -KILL "$cp" 2>/dev/null; wait "$cp" 2>/dev/null; return 99
}

cat_start $qmx
until_log '^python3' || fail "cat, hamlib: not started: $(cat "$tmp/err")"
kill -TERM "$cp"; cat_finish; rc=$?
[ "$rc" -eq 143 ] || fail "cat, hamlib: TERM gave exit $rc"
[ "$(log)" = "python3 -m link705tci.rigctld PYTHONPATH=$tmp/py|python3 TERM|varanny-run rx|" ] || fail "cat, hamlib: $(log)"
ok "cat, hamlib: the card's own rig control, which starts rigctld behind itself (tci/tests/test_rigctld_hamlib.py); TERM stops it, then the radio is returned to receive once, exit 143"

cat_start $tx
until_log '^python3' || fail "cat, lab599: not started: $(cat "$tmp/err")"
kill -HUP "$cp"; cat_finish; rc=$?
[ "$rc" -eq 129 ] || fail "cat, lab599: HUP gave exit $rc"
[ "$(log)" = "python3 -m link705tci.rigctld PYTHONPATH=$tmp/py|python3 TERM|varanny-run rx|" ] || fail "cat, lab599: $(log)"
ok "cat, lab599: python3 -m link705tci.rigctld from the server's directory; HUP stops it, then rx, exit 129"

: > "$tmp/cat-ends"
cat_start $qmx
cat_finish; rc=$?
[ "$rc" -eq 5 ] || fail "cat, program ends with 5: exit $rc"
[ "$(log)" = "python3 -m link705tci.rigctld PYTHONPATH=$tmp/py|varanny-run rx|" ] || fail "cat, program ends: $(log)"
echo 1 > "$tmp/rx-exit"
cat_start $tx
cat_finish; rc=$?
rm -f "$tmp/cat-ends" "$tmp/rx-exit"
[ "$rc" -eq 5 ] || fail "cat, rx fails: exit $rc"
grep -q 'receive' "$tmp/err" || fail "cat, rx fails: not said: $(cat "$tmp/err")"
ok "cat: the program ending by itself is followed by rx, with the program's exit; a failing rx is said, not fatal"

# The radio's status file: gone before the rig control starts, and once it has
# ended, before the return to receive (which can take seconds).
rig_status="$tmp/rig-status"
# status_gone WHAT WANT: no file is left, and what was seen of it is WANT.
status_gone() {
  [ -e "$rig_status" ] && fail "cat, status file, $1: still there"
  [ "$(tr '\n' '|' < "$tmp/rig-status-seen")" = "$2" ] || fail "cat, status file, $1: seen: $(tr '\n' '|' < "$tmp/rig-status-seen")"
}
for sig in TERM:143 HUP:129; do
  echo disconnected > "$rig_status"; : > "$tmp/rig-status-seen"
  cat_start $tx TCI_RIG_STATUS="$rig_status"
  until_log '^python3' || fail "cat, status file: not started: $(cat "$tmp/err")"
  [ -e "$rig_status" ] || fail "cat, status file: removed while the rig control runs"
  kill -"${sig%%:*}" "$cp"; cat_finish; rc=$?
  [ "$rc" -eq "${sig##*:}" ] || fail "cat, status file, ${sig%%:*}: exit $rc"
  status_gone "${sig%%:*}" "start none|rx none|"
done
: > "$tmp/cat-ends"; : > "$tmp/rig-status-seen"
cat_start $tx TCI_RIG_STATUS="$rig_status"; cat_finish; rc=$?; rm -f "$tmp/cat-ends"
[ "$rc" -eq 5 ] || fail "cat, status file, the program ends: exit $rc"
status_gone "the program ends" "start none|rx none|"
# The next rig control, started while this one's radio is still being returned
# to receive, has its own word on record: that one stays.
: > "$tmp/cat-ends"; : > "$tmp/next-cat"
cat_start $tx TCI_RIG_STATUS="$rig_status"; cat_finish; rm -f "$tmp/cat-ends" "$tmp/next-cat"
[ -e "$rig_status" ] || fail "cat, status file: the next rig control's was removed"
echo connected > "$rig_status"; : > "$tmp/rig-status-seen"
cat_start CAT_DRIVER=yaesu TCI_RIG_STATUS="$rig_status"; cat_finish; rc=$?
[ "$rc" -eq 1 ] || fail "cat, status file, unknown driver: exit $rc"
status_gone "unknown driver" ""
ok "cat: the status file is gone before the rig control starts, after it ended by itself or by TERM or HUP, and with an unknown driver"

# Another program holds the port (a rig control left running): nothing is
# started, and the radio is not returned to receive (that would open its
# serial port beside the program that holds it).
python3 -c 'import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(50); time.sleep(120)' "$catport" & holder=$!
for _ in $(seq 1 50); do (exec 3<>"/dev/tcp/127.0.0.1/$catport") 2>/dev/null && break; sleep 0.1; done
for radio in "$qmx" "$tx"; do
  cat_start $radio; cat_finish; rc=$?
  [ "$rc" -eq 1 ] || fail "cat, port held: exit $rc, not 1"
  [ -s "$tmp/log" ] && fail "cat, port held: $(log)"
  [ "$(wc -l < "$tmp/err")" -eq 1 ] && grep -q "$catport" "$tmp/err" || fail "cat, port held: not one line naming the port: $(cat "$tmp/err")"
done
echo connected > "$rig_status"; : > "$tmp/rig-status-seen"
cat_start $tx TCI_RIG_STATUS="$rig_status"; cat_finish; rc=$?
[ "$rc" -eq 1 ] || fail "cat, status file, port held: exit $rc"
status_gone "port held" ""
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
ok "cat: the port held by another program: exit 1, one line, nothing started and no return to receive"

for d in "" yaesu; do
  cat_start CAT_DRIVER="$d"; cat_finish; rc=$?
  [ "$rc" -eq 1 ] || fail "cat, driver '$d': exit $rc"
  grep -q -e '^rigctld' -e '^python3' "$tmp/log" && fail "cat, driver '$d': started $(log)"
done
env -i PATH="$PATH" bash "$helpers/varanny-cat.sh" >/dev/null 2>&1; [ $? -eq 2 ] || fail "cat without run: not exit 2"
ok "cat: an unknown or empty driver is exit 1, nothing started; without the word run, exit 2"

# --- varanny-precheck

cp "$helpers/tci-lib.sh" "$tmp/lib/"
# radio-config env: prints radio-lines, or exits 3 (no radio saved) without
# that file, 1 while radio-fails exists.
printf '#!/bin/sh\necho "$*" > "%s/radio-args"\n[ -e "%s/radio-fails" ] && { echo "radio-config: it broke" >&2; exit 1; }\n[ -e "%s/radio-lines" ] || { echo "no radio set" >&2; exit 3; }\ncat "%s/radio-lines"\n' \
  "$tmp" "$tmp" "$tmp" "$tmp" > "$tmp/lib/radio-config"; chmod 0755 "$tmp/lib/radio-config"
mkdir -p "$tmp/lib/hamlib"; printf '#!/bin/sh\n' > "$tmp/lib/hamlib/rigctld"; chmod 0755 "$tmp/lib/hamlib/rigctld"
for p in varanny xara; do printf '#!/bin/sh\n' > "$tmp/bin/$p.ok"; chmod 0755 "$tmp/bin/$p.ok"; done
: > "$tmp/py/link705tci/rigctld.py"
good_env() { printf 'VARANNY_CALL=AC8L\nVARANNY_PORT=8273\nVARA_PORT=8300\nVARANNY_RIG_PORT=4532\nXARA_HF_BANDWIDTH=2300\nXARA_UI_PORT=8085\nXARA_DRIVE_DB=\nXARA_REGISTERED=\n' > "$tmp/varanny.env"; }
precheck() { env -i PATH="$PATH" VARANNY_ENV_FILE="$tmp/varanny.env" TCI_ENV_FILE="$tmp/tci.env" \
  VARANNY_BIN="$tmp/bin/varanny.ok" XARA_BIN="$tmp/bin/xara.ok" LINK705_LIB="$tmp/lib" LINK705_RADIO_FILE="$tmp/radio.json" TCI_RADIOS="$tmp/radios" TCI_PYDIR="$tmp/py" \
  "$@" bash "$helpers/varanny-precheck.sh" >"$tmp/out" 2>"$tmp/err"; }
# A radio left in tci.env is not looked at.
good_env; printf 'CAT_DRIVER=hamlib\n' > "$tmp/tci.env"
printf 'CAT_DRIVER=hamlib\nCAT_DEVICE=/dev/x\n' > "$tmp/radio-lines"

precheck || fail "precheck, complete: exit $?: $(cat "$tmp/err")"
[ -s "$tmp/err" ] || [ -s "$tmp/out" ] && fail "precheck, complete: said $(cat "$tmp/err" "$tmp/out")"
[ "$(cat "$tmp/radio-args")" = "env $tmp/radio.json --radios $tmp/radios" ] || fail "precheck: radio-config called as: $(cat "$tmp/radio-args")"
sed -i.bak 's/^VARANNY_CALL=.*/VARANNY_CALL=/' "$tmp/varanny.env"; rm -f "$tmp/radio-lines"
precheck || fail "precheck, no callsign, no radio: exit $?: $(cat "$tmp/err")"
[ -s "$tmp/err" ] && fail "precheck, no callsign, no radio: said $(cat "$tmp/err")"
precheck TCI_RIGCTLD="$tmp/none" || fail "precheck, no radio, no rigctld: exit $?: $(cat "$tmp/err")"
printf 'CAT_DRIVER=lab599\n' > "$tmp/radio-lines"
precheck TCI_RIGCTLD="$tmp/none" || fail "precheck, lab599, no rigctld: exit $?: $(cat "$tmp/err")"
ok "precheck: silent and 0 on a complete card; no callsign, no radio, or a TX-500MP without rigctld is no problem"

# refused WHAT TEXT ARGS...: the precheck refuses, saying TEXT in a line.
refused() { local what=$1 text=$2; shift 2
  precheck "$@" && fail "precheck, $what: passed"
  grep -q -F -- "$text" "$tmp/err" || fail "precheck, $what: not said ($text): $(cat "$tmp/err")"
  grep -q 'not starting Varanny' "$tmp/err" || fail "precheck, $what: no closing line: $(cat "$tmp/err")"
}
good_env; printf 'CAT_DRIVER=hamlib\n' > "$tmp/radio-lines"
refused "no varanny.env" "$tmp/none.env" VARANNY_ENV_FILE="$tmp/none.env"
refused "no tci.env" "$tmp/none.env" TCI_ENV_FILE="$tmp/none.env"
refused "no varanny" "$tmp/none" VARANNY_BIN="$tmp/none"
refused "no xara" "$tmp/none" XARA_BIN="$tmp/none"
refused "hamlib, no rigctld" "$tmp/none" TCI_RIGCTLD="$tmp/none"
mv "$tmp/lib/hamlib/rigctld" "$tmp/rigctld.off"
refused "hamlib, no rigctld of the card's own" "$tmp/lib/hamlib/rigctld"
mv "$tmp/rigctld.off" "$tmp/lib/hamlib/rigctld"
: > "$tmp/radio-fails"
refused "radio-config fails" "radio-config: it broke"
rm -f "$tmp/radio-fails"
mv "$tmp/py/link705tci/rigctld.py" "$tmp/rigctld.py"
refused "no rig control server" "link705tci"
mv "$tmp/rigctld.py" "$tmp/py/link705tci/rigctld.py"
for k in VARANNY_PORT VARA_PORT VARANNY_RIG_PORT XARA_UI_PORT; do
  for v in "" 0 65536 80a -1 99999999; do
    good_env; sed -i.bak "s/^$k=.*/$k=$v/" "$tmp/varanny.env"
    refused "$k=$v" "$k"
  done
  good_env; sed -i.bak "s/^$k=.*/$k=65535/" "$tmp/varanny.env"
  precheck || fail "precheck, $k=65535: $(cat "$tmp/err")"
  good_env; printf '%s=1\n' "$k" >> "$tmp/varanny.env"
  precheck || fail "precheck, $k=1 on the last line: $(cat "$tmp/err")"
done
good_env; sed -i.bak '/^XARA_UI_PORT=/d' "$tmp/varanny.env"
precheck || fail "precheck, settings from before XARA_UI_PORT: $(cat "$tmp/err")"
ok "precheck: a settings file from before XARA_UI_PORT is no problem"
for v in "" 1000 2300x wide; do
  good_env; sed -i.bak "s/^XARA_HF_BANDWIDTH=.*/XARA_HF_BANDWIDTH=$v/" "$tmp/varanny.env"
  refused "bandwidth $v" "XARA_HF_BANDWIDTH"
done
for v in 500 2300 2750; do
  good_env; sed -i.bak "s/^XARA_HF_BANDWIDTH=.*/XARA_HF_BANDWIDTH=$v/" "$tmp/varanny.env"
  precheck || fail "precheck, bandwidth $v: $(cat "$tmp/err")"
done
good_env
precheck VARANNY_BIN="$tmp/none" XARA_BIN="$tmp/none" && fail "precheck, two problems: passed"
[ "$(grep -c "$tmp/none" "$tmp/err")" -eq 2 ] || fail "precheck, two problems: not a line each: $(cat "$tmp/err")"
ok "precheck: each problem its line and exit 1: a settings file unreadable, varanny or xara missing, the rig control server missing, hamlib without rigctld, a port not 1 to 65535, a bandwidth not 500, 2300 or 2750"
