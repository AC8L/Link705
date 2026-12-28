#!/usr/bin/env bash
# Tests for deploy/helpers/tcibridge-run.sh: TCIBridge's launcher under
# link705-tci.service (check, the start with its settings and environment,
# and the return to receive).
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
# The physical path: tcibridge-config follows no link on the way to a file (/var is one on a Mac).
tmp="$(cd "$(mktemp -d)" && pwd -P)"; trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

lib="$tmp/lib"; home="$tmp/opt/current"; rund="$tmp/run"; saved="$tmp/etc/tcibridge.json"
mkdir -p "$lib" "$tmp/etc" "$tmp/dev"
cp "$repo/deploy/helpers/tcibridge-config.py" "$lib/tcibridge-config"
cp "$repo/deploy/helpers/tcibridge-ports.sh" "$lib/tcibridge-ports"
chmod 755 "$lib"/*
: > "$tmp/dev/ttySC0"; : > "$tmp/dev/ttySC1"

# The program: tci-bridge logs its arguments and what the launcher gave it,
# then lives until it is ended; rigctl logs its arguments, lists two radios
# for -l, and answers as $tmp/rigctl.rc and $tmp/rigctl.out say.
program() {
  mkdir -p "$home/hamlib/bin"
  cat > "$home/tci-bridge" <<F
#!/bin/sh
{ echo "tci-bridge \$*"; echo "PATH=\$PATH"; echo "TCIBRIDGE_SERIAL_DIR=\$TCIBRIDGE_SERIAL_DIR"
  echo "LINK705_REAL_RIGCTLD=\$LINK705_REAL_RIGCTLD"; echo "LINK705_MAX_TX=\$LINK705_MAX_TX"
  echo "LINK705_TCIB_CONFIG=\$LINK705_TCIB_CONFIG"; echo "config: \$(tr -d ' \n' < "\$LINK705_TCIB_CONFIG")"
  echo "ports: \$(ls "\$TCIBRIDGE_SERIAL_DIR" | tr '\n' ' ')"; echo "pid: \$\$"; } > "$tmp/started"
[ -e "$tmp/stay" ] && exec sleep 30
exit 0
F
  cat > "$home/hamlib/bin/rigctl" <<F
#!/bin/sh
echo "rigctl \$*" >> "$tmp/calls"
if [ "\$1" = -l ]; then
  echo " Rig #  Mfg                    Model                   Version         Status      Macro"
  echo "  2057  QRP Labs               QMX                     20250128.0      Stable      RIG_MODEL_QRPLABS_QMX"
  echo "  2060  Lab599                 TX-500MP                20261226.0      Untested    RIG_MODEL_LAB599_TX500MP"
  exit 0
fi
n=\$(cat "$tmp/rigctl.n" 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > "$tmp/rigctl.n"
if [ -e "$tmp/rigctl.busy" ] && [ \$n -le "\$(cat "$tmp/rigctl.busy")" ]; then echo "rig_open: error = Device or resource busy" >&2; exit 2; fi
cat "$tmp/rigctl.out" 2>/dev/null; exit "\$(cat "$tmp/rigctl.rc" 2>/dev/null || echo 0)"
F
  printf '#!/bin/sh\nexit 0\n' > "$home/hamlib/bin/rigctld"
  chmod 755 "$home/tci-bridge" "$home/hamlib/bin/rigctl" "$home/hamlib/bin/rigctld"
}
cat > "$tmp/arecord" <<'F'
#!/bin/sh
echo "**** List of CAPTURE Hardware Devices ****"
echo "card 1: DigirigZero [DigirigZero], device 0: bcm2835-i2s-wm8960-hifi wm8960-hifi-0 [x]"
echo "  Subdevices: 1/1"
echo "card 2: Transceiver [QMX Transceiver], device 0: USB Audio [USB Audio]"
F
chmod 755 "$tmp/arecord"
run() { env "$@" LINK705_LIB="$lib" LINK705_SHARE="$tmp/share" TCIBRIDGE_HOME="$home" TCIBRIDGE_RUN="$rund" TCIBRIDGE_SAVED="$saved" \
  TCIBRIDGE_ARECORD="$tmp/arecord" TCIBRIDGE_BY_ID="$tmp/dev/serial/by-id" TCIBRIDGE_HAT_A="$tmp/dev/ttySC0" \
  TCIBRIDGE_HAT_B="$tmp/dev/ttySC1" TCI_WAIT_SECONDS=0.2 bash "$repo/deploy/helpers/tcibridge-run.sh" "${args[@]}" >"$tmp/out" 2>"$tmp/err"; }
tci() { args=("$@"); }
started() { grep -m1 "^$1" "$tmp/started" | sed "s|^$1||"; }
calls() { tr '\n' '|' < "$tmp/calls" 2>/dev/null; }
reset() { rm -rf "$rund" "$saved" "$tmp/started" "$tmp/calls" "$tmp/rigctl."* "$tmp/stay"; }
MP='"rig_model":2060,"rig_name":"Lab599TX-500MP","serial_port":"'"$rund"'/ports/Digirig_Zero-Radio_B","baud_rate":9600,"ptt_type":"RIG","audio_device":"DigirigZero(plughw:DigirigZero,0)","rigctld_port":4532'
# The card's devices are this test's made-up ones: the launcher, the ports
# helper and the settings helper are given the same places.
found=(TCI_RADIO=tx500mp CAT_DRIVER=lab599 CAT_DEVICE="$tmp/dev/ttySC1" CAT_BAUD=9600 TCI_AUDIO_DEVICE=plughw:CARD=DigirigZero,DEV=0)

# --- check

tci check
run; [ $? -eq 1 ] || fail "check, nothing installed: not exit 1"
grep -q -x "tcibridge-run: TCIBridge is not installed: install it on the TCI tab, or choose Link705 there" "$tmp/err" || fail "check, nothing installed: $(cat "$tmp/err")"
program
run || fail "check, installed: exit $?: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] && [ ! -s "$tmp/out" ] || fail "check, installed: said something"
for f in tci-bridge hamlib/bin/rigctl hamlib/bin/rigctld; do
  chmod 644 "$home/$f"; run && fail "check: passed with $f not executable"; chmod 755 "$home/$f"
  mv "$home/$f" "$home/$f.away"; run && fail "check: passed without $f"; mv "$home/$f.away" "$home/$f"
done
ok "check passes only with tci-bridge, rigctl and rigctld of the build executable, and says what to do"

# --- the start

reset; tci
run "${found[@]}" TCI_PORT=40001 TCI_MAX_TX_SECONDS=120 || fail "first start: exit $?: $(cat "$tmp/err")"
[ "$(started tci-bridge)" = " --port 40001 --web-port 58080 --config-dir $rund/tcibridge" ] || fail "first start: arguments: $(started tci-bridge)"
[ "$(started PATH=)" = "$lib/tcibridge-bin:$home/hamlib/bin:/usr/bin:/bin" ] || fail "first start: PATH $(started PATH=)"
[ "$(started TCIBRIDGE_SERIAL_DIR=)" = "$rund/ports" ] || fail "first start: TCIBRIDGE_SERIAL_DIR"
[ "$(started LINK705_REAL_RIGCTLD=)" = "$home/hamlib/bin/rigctld" ] || fail "first start: LINK705_REAL_RIGCTLD"
[ "$(started LINK705_MAX_TX=)" = 120 ] || fail "first start: LINK705_MAX_TX $(started LINK705_MAX_TX=)"
[ "$(started LINK705_TCIB_CONFIG=)" = "$rund/tcibridge/config.json" ] || fail "first start: LINK705_TCIB_CONFIG"
[ "$(started 'ports: ')" = "Digirig_Zero-Radio_A Digirig_Zero-Radio_B " ] || fail "first start: ports $(started 'ports: ')"
[ "$(started 'config: ')" = "{$MP}" ] || fail "first start: the settings are not the found radio's: $(started 'config: ')"
ok "the first start: the radio the card found, its name from Hamlib's list, the hat's sound device as TCIBridge names it, the ports folder, the stand-ins first in PATH"

reset
run TCI_RADIO= CAT_DRIVER= || fail "first start, no radio: exit $?"
[ "$(started 'config: ')" = '{"rigctld_port":4532}' ] || fail "first start, no radio: $(started 'config: ')"
[ "$(started tci-bridge)" = " --port 40001 --web-port 58080 --config-dir $rund/tcibridge" ] || fail "defaults: $(started tci-bridge)"
[ "$(started LINK705_MAX_TX=)" = 180 ] || fail "defaults: LINK705_MAX_TX $(started LINK705_MAX_TX=)"
ok "with no radio found the settings name none; the port is 40001 and the limit 180 s when the unit names neither"

reset
run TCI_RADIO=qmx CAT_DRIVER=hamlib HAMLIB_MODEL=2057 CAT_BAUD=115200 CAT_DEVICE="$tmp/dev/serial/by-id/usb-QMX" TCI_AUDIO_DEVICE=plughw:CARD=Transceiver,DEV=0 || fail "hamlib radio: exit $?"
[ "$(started 'config: ')" = '{"rig_model":2057,"rig_name":"QRPLabsQMX","serial_port":"'"$rund"'/ports/usb-QMX","baud_rate":115200,"ptt_type":"RIG","audio_device":"QMXTransceiver(plughw:Transceiver,0)","rigctld_port":4532}' ] || fail "hamlib radio: $(started 'config: ')"
ok "a Hamlib radio the card found is pre-set by its model, with its name and its own sound card"

reset
printf '{"rig_model": 1035, "rig_name": "Yaesu FT-991", "serial_port": "/dev/ttyUSB0", "baud_rate": 38400, "rigctld_port": 4532}' > "$saved"
run "${found[@]}" || fail "saved: exit $?"
[ "$(started 'config: ')" = '{"rig_model":1035,"rig_name":"YaesuFT-991","serial_port":"/dev/ttyUSB0","baud_rate":38400,"rigctld_port":4532}' ] || fail "saved: $(started 'config: ')"
ok "saved settings win over the found radio"

printf '{"rig_model": 3073, "rig_name": "Icom IC-7300", "rigctld_port": 4532}' > "$rund/tcibridge/config.json"
run "${found[@]}" || fail "running: exit $?"
[ "$(started 'config: ')" = '{"rig_model":3073,"rig_name":"IcomIC-7300","rigctld_port":4532}' ] || fail "running: $(started 'config: ')"
ok "settings already running (a restart) are kept as they are"

printf 'not json' > "$rund/tcibridge/config.json"; printf '{"rig_model": "x"}' > "$saved"
run "${found[@]}" || fail "both bad: exit $?"
[ "$(started 'config: ')" = "{$MP}" ] || fail "both bad: $(started 'config: ')"
rm "$rund/tcibridge/config.json"; ln -s "$saved" "$rund/tcibridge/config.json"; printf '{"rig_model": 1035}' > "$saved"
run "${found[@]}" || fail "a link: exit $?"
[ ! -L "$rund/tcibridge/config.json" ] || fail "a link in place of the running settings was kept"
[ "$(started 'config: ')" = '{"rig_model":1035}' ] || fail "a link: $(started 'config: ')"
ok "running or saved settings that are not acceptable are not used; a link in place of the running file is replaced"

reset; : > "$tmp/stay"
run "${found[@]}" 2>/dev/null & pid=$!; disown "$pid"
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

reset; rm -rf "$home"
run; [ $? -eq 1 ] || fail "start, not installed: not exit 1"
grep -q "TCIBridge is not installed" "$tmp/err" || fail "start, not installed: $(cat "$tmp/err")"
program

# --- rx

reset; tci rx
run || fail "rx, no settings: exit $?"
[ ! -e "$tmp/calls" ] || fail "rx, no settings: $(calls)"
printf '{"rig_model": 2060, "rig_name": "Lab599 TX-500MP", "serial_port": "%s/ports/Digirig_Zero-Radio_B", "baud_rate": 9600}' "$rund" > "$saved"
run || fail "rx, saved: exit $?: $(cat "$tmp/err")"
[ "$(calls)" = "rigctl -m 2060 -r $tmp/dev/ttySC1 -s 9600 --set-conf=rts_state=OFF,dtr_state=OFF T 0|" ] || fail "rx, saved: $(calls)"
ok "rx before the first start reads the saved settings: PTT off by rigctl on the hat's own port, RTS and DTR held off"

rm -f "$tmp/calls"; mkdir -p "$rund/tcibridge"
printf '{"rig_model": 2057, "serial_port": "%s/ports/usb-QMX", "baud_rate": 115200}' "$rund" > "$rund/tcibridge/config.json"
run || fail "rx, running: exit $?"
[ "$(calls)" = "rigctl -m 2057 -r $tmp/dev/serial/by-id/usb-QMX -s 115200 --set-conf=rts_state=OFF,dtr_state=OFF T 0|" ] || fail "rx, running: $(calls)"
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
run || fail "rx, not installed: exit $?"
[ ! -e "$tmp/calls" ] || fail "rx, not installed: $(calls)"
ok "rx without the program does nothing"

tci serve; run; [ $? -eq 2 ] || fail "an unknown word: not exit 2"
tci rx now; run; [ $? -eq 2 ] || fail "two words: not exit 2"
ok "wrong use is exit 2"
echo "all tcibridge-run tests passed"
