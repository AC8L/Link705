#!/usr/bin/env bash
# Tests for deploy/helpers/tcibridge-run.sh: TCIBridge's launcher under
# link705-tci.service (check, the start with its settings and environment,
# and the return to receive).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
# The physical path: radio-config follows no link on the way to a file (/var is one on a Mac).
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }
tmp="$(mktemp -d)" && [ -d "$tmp" ] && tmp="$(cd "$tmp" && pwd -P)" || fail "there is no temporary folder"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT

lib="$tmp/lib"; home="$tmp/usr/local/bin"; rund="$tmp/run"; saved="$tmp/etc/radio.json"
mkdir -p "$lib" "$tmp/etc" "$tmp/dev"
cp "$repo/deploy/helpers/radio-config.py" "$lib/radio-config"
cp "$repo/deploy/helpers/tcibridge-ports.sh" "$lib/tcibridge-ports"
chmod 755 "$lib"/*
: > "$tmp/dev/ttySC0"; : > "$tmp/dev/ttySC1"

# The program: tci-bridge logs its arguments and what the launcher gave it,
# then lives until it is ended. The card's Hamlib: rigctl logs its arguments
# and answers as $tmp/rigctl.rc and $tmp/rigctl.out say. No other copy of
# Hamlib is made: nothing may need one.
program() {
  mkdir -p "$home" "$lib/hamlib"
  cat > "$home/tci-bridge" <<F
#!/bin/sh
{ echo "tci-bridge \$*"; echo "PATH=\$PATH"; echo "TCIBRIDGE_SERIAL_DIR=\$TCIBRIDGE_SERIAL_DIR"
  echo "LINK705_REAL_RIGCTLD=\$LINK705_REAL_RIGCTLD"; echo "LINK705_MAX_TX=\$LINK705_MAX_TX"
  echo "LINK705_TCIB_CONFIG=\$LINK705_TCIB_CONFIG"; echo "config: \$(tr -d ' \n' < "\$LINK705_TCIB_CONFIG")"
  echo "ports: \$(ls "\$TCIBRIDGE_SERIAL_DIR" | tr '\n' ' ')"; echo "pid: \$\$"; } > "$tmp/started"
[ -e "$tmp/stay" ] && exec sleep 30
exit 0
F
  cat > "$lib/hamlib/rigctl" <<F
#!/bin/sh
echo "rigctl \$*" >> "$tmp/calls"
n=\$(cat "$tmp/rigctl.n" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$tmp/rigctl.n"
if [ -e "$tmp/rigctl.busy" ] && [ \$n -le "\$(cat "$tmp/rigctl.busy")" ]; then echo "rig_open: error = Device or resource busy" >&2; exit 2; fi
cat "$tmp/rigctl.out" 2>/dev/null; exit "\$(cat "$tmp/rigctl.rc" 2>/dev/null || echo 0)"
F
  printf '#!/bin/sh\nexit 0\n' > "$lib/hamlib/rigctld"
  chmod 755 "$home/tci-bridge" "$lib/hamlib/rigctl" "$lib/hamlib/rigctld"
}
cat > "$tmp/arecord" <<'F'
#!/bin/sh
echo "**** List of CAPTURE Hardware Devices ****"
echo "card 1: DigirigZero [DigirigZero], device 0: bcm2835-i2s-wm8960-hifi wm8960-hifi-0 [x]"
echo "  Subdevices: 1/1"
echo "card 2: Transceiver [QMX Transceiver], device 0: USB Audio [USB Audio]"
F
chmod 755 "$tmp/arecord"
run() { env "$@" LINK705_LIB="$lib" TCIBRIDGE_HOME="$home" TCIBRIDGE_RUN="$rund" TCIBRIDGE_SAVED="$saved" \
  TCIBRIDGE_ARECORD="$tmp/arecord" TCIBRIDGE_BY_ID="$tmp/dev/serial/by-id" TCIBRIDGE_HAT_A="$tmp/dev/ttySC0" \
  TCIBRIDGE_HAT_B="$tmp/dev/ttySC1" TCI_WAIT_SECONDS=0.2 bash "$repo/deploy/helpers/tcibridge-run.sh" "${args[@]}" >"$tmp/out" 2>"$tmp/err"; }
tci() { args=("$@"); }
started() { grep -m1 "^$1" "$tmp/started" | sed "s|^$1||"; }
calls() { tr '\n' '|' < "$tmp/calls" 2>/dev/null; }
reset() { rm -rf "$rund" "$saved" "$tmp/started" "$tmp/calls" "$tmp/rigctl."* "$tmp/stay"; }
MP='"rig_model":2060,"rig_name":"Lab599TX-500MP","serial_port":"'"$rund"'/ports/Digirig_Zero-Radio_B","baud_rate":9600,"ptt_type":"RIG","audio_device":"DigirigZero(plughw:DigirigZero,0)","rigctld_port":4532'
# The radio saved on the card. The card's devices are this test's made-up
# ones: the ports helper and the settings helper are given the same places.
save_mp() { printf '{"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": "%s", "baud_rate": 9600, "ptt_type": "RIG", "audio_device": "DigirigZero"}' "$tmp/dev/ttySC1" > "$saved"; }

# --- the default place

# Traced, because this machine's /usr/local/bin is only read.
env -u TCIBRIDGE_HOME LINK705_LIB="$lib" bash -x "$repo/deploy/helpers/tcibridge-run.sh" check >"$tmp/out" 2>"$tmp/err"
grep -q -x -F "+ bridge=/usr/local/bin/tci-bridge" "$tmp/err" || fail "the default: $(grep '^+ bridge=' "$tmp/err")"
ok "the program is /usr/local/bin/tci-bridge when nothing names another folder"

# --- check

tci check
run; [ $? -eq 1 ] || fail "check, no program: not exit 1"
grep -q -x "tcibridge-run: TCIBridge's program is missing: run the installer, or choose Link705 on the TCI tab" "$tmp/err" || fail "check, no program: $(cat "$tmp/err")"
program
run || fail "check, the program there: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] && [ ! -s "$tmp/out" ] || fail "check, the program there: said something"
for f in "$home/tci-bridge" "$lib/hamlib/rigctl" "$lib/hamlib/rigctld"; do
  case "$f" in "$home"/*) says="TCIBridge's program is missing: run the installer, or choose Link705 on the TCI tab" ;; *) says="the card's Hamlib is missing: run the installer" ;; esac
  chmod 644 "$f"; run; [ $? -eq 1 ] || fail "check: not exit 1 with $f not executable"; chmod 755 "$f"
  [ "$(cat "$tmp/err")" = "tcibridge-run: $says" ] || fail "check, $f not executable: $(cat "$tmp/err")"
  mv "$f" "$f.away"; run; [ $? -eq 1 ] || fail "check: not exit 1 without $f"; mv "$f.away" "$f"
  [ "$(cat "$tmp/err")" = "tcibridge-run: $says" ] || fail "check, without $f: $(cat "$tmp/err")"
done
ok "check passes only with tci-bridge and the card's own rigctl and rigctld executable, needs no other Hamlib, and says which is missing"

# --- the start

reset; tci; save_mp; before=$(cat "$saved")
run TCI_PORT=40001 TCI_MAX_TX_SECONDS=120 || fail "start: exit $?: $(cat "$tmp/err")"
[ "$(started tci-bridge)" = " --port 40001 --web-port 58081 --config-dir $rund/tcibridge" ] || fail "start: arguments: $(started tci-bridge)"
[ "$(started PATH=)" = "$lib/tcibridge-bin:$lib/hamlib:/usr/bin:/bin" ] || fail "start: PATH $(started PATH=)"
[ "$(started TCIBRIDGE_SERIAL_DIR=)" = "$rund/ports" ] || fail "start: TCIBRIDGE_SERIAL_DIR"
[ "$(started LINK705_REAL_RIGCTLD=)" = "$lib/hamlib/rigctld" ] || fail "start: LINK705_REAL_RIGCTLD $(started LINK705_REAL_RIGCTLD=)"
[ "$(started LINK705_MAX_TX=)" = 120 ] || fail "start: LINK705_MAX_TX $(started LINK705_MAX_TX=)"
[ "$(started LINK705_TCIB_CONFIG=)" = "$rund/tcibridge/config.json" ] || fail "start: LINK705_TCIB_CONFIG"
[ "$(started 'ports: ')" = "Digirig_Zero-Radio_A Digirig_Zero-Radio_B " ] || fail "start: ports $(started 'ports: ')"
[ "$(started 'config: ')" = "{$MP}" ] || fail "start: the settings are not the saved radio's: $(started 'config: ')"
[ "$(cat "$saved")" = "$before" ] || fail "start: the saved radio was changed"
[ ! -e "$tmp/calls" ] || fail "start: rigctl was run: $(calls)"
ok "the start: the saved radio, its port and the hat's sound card as TCIBridge names them, the ports folder, the stand-ins and then the card's Hamlib first in PATH"

reset
run TCI_RADIO=tx500mp CAT_DRIVER=lab599 CAT_DEVICE="$tmp/dev/ttySC1" CAT_BAUD=9600 || fail "no radio saved: exit $?: $(cat "$tmp/err")"
[ "$(started 'config: ')" = '{"rigctld_port":4532}' ] || fail "no radio saved: $(started 'config: ')"
[ "$(started tci-bridge)" = " --port 40001 --web-port 58081 --config-dir $rund/tcibridge" ] || fail "defaults: $(started tci-bridge)"
[ "$(started LINK705_MAX_TX=)" = 180 ] || fail "defaults: LINK705_MAX_TX $(started LINK705_MAX_TX=)"
[ ! -e "$saved" ] || fail "no radio saved: the launcher saved one"
ok "with no radio saved the settings name none, whatever the unit's environment names; the port is 40001 and the limit 180 s when the unit names neither"

reset
printf '{"rig_model": 2057, "rig_name": "QRP Labs QMX", "serial_port": "%s", "baud_rate": 115200, "ptt_type": "RTS", "audio_device": "Transceiver"}' "$tmp/dev/serial/by-id/usb-QMX" > "$saved"
run || fail "USB radio: exit $?"
[ "$(started 'config: ')" = '{"rig_model":2057,"rig_name":"QRPLabsQMX","serial_port":"'"$rund"'/ports/usb-QMX","baud_rate":115200,"ptt_type":"RTS","audio_device":"QMXTransceiver(plughw:Transceiver,0)","rigctld_port":4532}' ] || fail "USB radio: $(started 'config: ')"
ok "a USB radio: its port by its name in the ports folder, its PTT method, its sound card with the name arecord gives it"

# config.json is made anew at every start: what /run still holds never wins.
save_mp
for old in '{"rig_model": 3073, "rig_name": "Icom IC-7300", "rigctld_port": 4532}' 'not json'; do
  printf '%s' "$old" > "$rund/tcibridge/config.json"
  run || fail "a restart over '$old': exit $?"
  [ "$(started 'config: ')" = "{$MP}" ] || fail "a restart over '$old': $(started 'config: ')"
done
rm "$rund/tcibridge/config.json"; printf 'elsewhere' > "$tmp/elsewhere"; ln -s "$tmp/elsewhere" "$rund/tcibridge/config.json"
run || fail "a link: exit $?"
[ ! -L "$rund/tcibridge/config.json" ] && [ "$(cat "$tmp/elsewhere")" = elsewhere ] || fail "a link in place of the running settings was kept or written through"
[ "$(started 'config: ')" = "{$MP}" ] || fail "a link: $(started 'config: ')"
ok "the saved radio replaces the settings left in /run at every start, acceptable or not; a link in their place is replaced"

for bad in 'not json' '{"rig_model": "x"}'; do
  printf '%s' "$bad" > "$saved"
  run || fail "a damaged saved radio '$bad': exit $?"
  [ "$(started 'config: ')" = '{"rigctld_port":4532}' ] || fail "a damaged saved radio '$bad': $(started 'config: ')"
done
ok "a damaged saved radio is no radio saved"

reset; : > "$tmp/stay"
save_mp; run 2>/dev/null & pid=$!; disown "$pid"
for _ in $(seq 50); do [ -s "$tmp/started" ] && break; sleep 0.1; done
[ -s "$tmp/started" ] || fail "refresh: never started"
mkdir -p "$tmp/dev/serial/by-id"; : > "$tmp/dev/serial/by-id/usb-NEW"
for _ in $(seq 30); do [ -L "$rund/ports/usb-NEW" ] && break; sleep 0.1; done
[ -L "$rund/ports/usb-NEW" ] || fail "refresh: a port plugged in later never appeared"
# The program took the launcher's place: of the launcher only the refresher is left.
script="$repo/deploy/helpers/tcibridge-run.sh"
[ "$(pgrep -f "$script" | wc -l | tr -d ' ')" = 1 ] || fail "refresh: $(pgrep -f "$script" | wc -l) processes of the launcher, not the refresher alone"
kill "$(started 'pid: ')"
for _ in $(seq 30); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
kill -0 "$pid" 2>/dev/null && fail "refresh: the launcher did not end with the program"
for _ in $(seq 30); do pgrep -f "$script" >/dev/null || break; sleep 0.1; done
pgrep -f "$script" >/dev/null && fail "refresh: the refresher outlived the program"
rm -rf "$tmp/dev/serial"
ok "a port plugged in while it serves appears in the folder; the program takes the launcher's place, and the refresher ends with it"

p=$(sed -n 's/^exec .*--web-port \([0-9]*\) .*/\1/p' "$script")
[ "$p" = 58081 ] || fail "the launcher's web port is $p"
page=$(sed -n 's/^PORT = \([0-9]*\)$/\1/p' "$repo/deploy/helpers/tci-page.py")
[ -n "$page" ] && [ "$page" != "$p" ] || fail "tci-page's port ($page) and TCIBridge's page ($p) must differ"
[ "$(grep -c "\"$p\"\|= $p\$" "$repo/deploy/helpers/card-state.py")" = 2 ] || fail "card-state does not ask TCIBridge's page on $p"
[ "$(sed -n 's/.*tcp dport \([0-9]*\) drop$/\1/p' "$repo/deploy/tcibridge-page.nft")" = "$p" ] || fail "the packet filter rule does not close TCIBridge's page on $p"
ok "the launcher, card-state and the packet filter rule name the same port for TCIBridge's page, 58081"

reset; rm -rf "$home"
run; [ $? -eq 1 ] || fail "start, no program: not exit 1"
grep -q "TCIBridge's program is missing" "$tmp/err" || fail "start, no program: $(cat "$tmp/err")"
program

# --- rx

reset; tci rx
run || fail "rx, no settings: exit $?"
[ ! -e "$tmp/calls" ] || fail "rx, no settings: $(calls)"
save_mp
run || fail "rx, saved: exit $?: $(cat "$tmp/err")"
[ "$(calls)" = "rigctl -m 2060 -r $tmp/dev/ttySC1 -s 9600 --set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF T 0|" ] || fail "rx, saved: $(calls)"
ok "rx before the first start reads the saved radio: PTT off by the card's rigctl on the hat's own port, RTS and DTR held off"

rm -f "$tmp/calls"; mkdir -p "$rund/tcibridge"
printf '{"rig_model": 2057, "serial_port": "%s/ports/usb-QMX", "baud_rate": 115200}' "$rund" > "$rund/tcibridge/config.json"
run || fail "rx, running: exit $?"
[ "$(calls)" = "rigctl -m 2057 -r $tmp/dev/serial/by-id/usb-QMX -s 115200 --set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF T 0|" ] || fail "rx, running: $(calls)"
ok "rx reads the running settings before the saved ones, and names a USB port by its stable name"

for cfg in '{"rig_model": 1, "serial_port": "/dev/ttyUSB0", "baud_rate": 9600}' '{"rig_model": 2060, "baud_rate": 9600}' \
           '{"rig_model": 2060, "serial_port": "", "baud_rate": 9600}' '{"serial_port": "/dev/ttyUSB0", "baud_rate": 9600}' \
           '{"rig_model": 2060, "serial_port": "/dev/ttyUSB0"}'; do
  rm -f "$tmp/calls" "$saved"; printf '%s' "$cfg" > "$rund/tcibridge/config.json"
  run || fail "rx, $cfg: exit $?"
  [ ! -e "$tmp/calls" ] || fail "rx, $cfg: $(calls)"
done
ok "rx does nothing for Hamlib's dummy radio or settings without a model, a port or a baud rate"

printf '{"rig_model": 2060, "serial_port": "/dev/ttyUSB0", "baud_rate": 9600}' > "$rund/tcibridge/config.json"
rm -f "$tmp/calls" "$tmp/rigctl.n"; echo 2 > "$tmp/rigctl.busy"
run TCIBRIDGE_RX_PAUSE=0.05 || fail "rx, busy twice: exit $?"
[ "$(grep -c 'T 0' "$tmp/calls")" = 3 ] || fail "rx, busy twice: $(calls)"
grep -q "returned to receive at try 3" "$tmp/err" || fail "rx, busy twice: $(cat "$tmp/err")"
rm -f "$tmp/calls" "$tmp/rigctl.n"; echo 99 > "$tmp/rigctl.busy"
run TCIBRIDGE_RX_PAUSE=0.01; [ $? -eq 2 ] || fail "rx, always busy: not rigctl's exit"
[ "$(grep -c 'T 0' "$tmp/calls")" = 11 ] || fail "rx, always busy: $(grep -c 'T 0' "$tmp/calls") tries"
rm -f "$tmp/calls" "$tmp/rigctl.n" "$tmp/rigctl.busy"; echo 1 > "$tmp/rigctl.rc"; echo "no answer" > "$tmp/rigctl.out"
run; [ $? -eq 1 ] || fail "rx, failed: not exit 1"
[ "$(grep -c 'T 0' "$tmp/calls")" = 1 ] || fail "rx, failed: tried again without the port being busy"
grep -q "could not be returned to receive" "$tmp/err" || fail "rx, failed: $(cat "$tmp/err")"
ok "rx tries a busy port again (10 more times), gives rigctl's exit, and says a failure"

rm -rf "$home" "$tmp/calls"
run || fail "rx, no program: exit $?"
[ ! -e "$tmp/calls" ] || fail "rx, no program: $(calls)"
program; save_mp; rm "$lib/hamlib/rigctld"
run || fail "rx, no Hamlib: exit $?"
[ ! -e "$tmp/calls" ] || fail "rx, no Hamlib: $(calls)"
ok "rx without the program or the card's Hamlib does nothing"

tci serve; run; [ $? -eq 2 ] || fail "an unknown word: not exit 2"
tci rx now; run; [ $? -eq 2 ] || fail "two words: not exit 2"
ok "wrong use is exit 2"
echo "all tcibridge-run tests passed"
