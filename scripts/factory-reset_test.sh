#!/usr/bin/env bash
# Tests for deploy/helpers/factory-reset.sh: the card back as a fresh install
# leaves it. The made-up card is made by the installer itself
# (install-card.sh --files-only --root) on a stand-in for a stock system, so
# the reset's result is compared with what a fresh install gives, file by
# file, with modes and checksums. Nothing outside $tmp is touched: every path
# goes through LINK705_ROOT, and every program that would change a running
# system is a fake.
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$here/.."
script="$repo/deploy/helpers/factory-reset.sh"
tmp="$(mktemp -d)"
# Everything below is removed with rm -rf "$tmp": it must be a new directory, never /.
case "$tmp" in ''|/) echo "FAIL: mktemp -d gave '$tmp'; not running" >&2; exit 1 ;; esac
[ -d "$tmp" ] || { echo "FAIL: mktemp -d gave '$tmp', which is not a directory; not running" >&2; exit 1; }
trap '/bin/rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
ok() { echo "ok - $1"; }

# The stand-in for what "make card-install" copies to the card.
src="$tmp/src"
mkdir -p "$src/bin" "$src/scripts" "$src/web"
printf 'link705d stand-in\n' > "$src/bin/link705d"
printf 'benchprobe stand-in\n' > "$src/bin/benchprobe"
cp -R "$repo/deploy" "$src/deploy"
cp -R "$repo/web/link705web" "$src/web/link705web"
for s in install-card.sh install-qft8.sh bridge-env-update.sh watch-cat.sh; do cp "$repo/scripts/$s" "$src/scripts/$s"; done
cp "$repo/VERSION" "$src/VERSION"

# Fakes, each noting its name and arguments in $tmp/calls.
mkdir -p "$tmp/bin" "$tmp/lib"
fake() { printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; }
# systemctl is-active answers from $tmp/active (inactive without it).
fake systemctl '[ "$1" = is-active ] && { cat '"$tmp"'/active 2>/dev/null || echo inactive; }; exit 0'
# flock: descriptor 7 (qFT8's lock) is taken when $tmp/fetch-busy exists, 8
# (the radio lock) when $tmp/radio-busy does.
# With $tmp/radio-busy-later, the radio lock is free the first time and taken after.
fake flock 'case "$*" in *" 7") [ -e '"$tmp"'/fetch-busy ] && exit 1 ;; *" 8") [ -e '"$tmp"'/radio-busy ] && exit 1
  if [ -e '"$tmp"'/radio-busy-later ]; then n=$(( $(cat '"$tmp"'/radio-n 2>/dev/null || echo 0) + 1 )); echo $n > '"$tmp"'/radio-n; [ $n -ge 2 ] && exit 1; fi ;; esac; exit 0'
# mount and findmnt: / from $tmp/opts; /boot/firmware is a separate mount only
# while $tmp/boot-opts exists (findmnt fails for it otherwise), and its
# remount to writable fails when $tmp/boot-rw-fails exists.
fake mount 'case "$*" in
  *" /boot/firmware") case "$*" in *remount,rw*) [ -e '"$tmp"'/boot-rw-fails ] && exit 32; echo rw > '"$tmp"'/boot-opts ;; *remount,ro*) echo ro > '"$tmp"'/boot-opts ;; esac ;;
  *remount,rw*) echo rw > '"$tmp"'/opts ;; *remount,ro*) [ -e '"$tmp"'/ro-fails ] && exit 1; echo ro > '"$tmp"'/opts ;; esac'
cat > "$tmp/bin/findmnt" <<EOT
#!/bin/sh
case "\$*" in *" /boot/firmware") [ -e "$tmp/boot-opts" ] || exit 1; cat "$tmp/boot-opts"; exit 0 ;; esac
cat "$tmp/opts"
EOT
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sync"
fake systemd-run
fake chown
# rm and mv note every call and do it; rm fails for a path that holds the text
# in $tmp/rm-fails, when that file exists.
fake rm '[ -e '"$tmp"'/rm-fails ] && case "$*" in *"$(cat '"$tmp"'/rm-fails)"*) exit 1 ;; esac; exec /bin/rm "$@"'
fake mv 'exec /bin/mv "$@"'
chmod 0755 "$tmp/bin/"*
# The helpers the reset runs: set-mode is a fake that stops the bridge (unless
# $tmp/setmode-keeps-bridge exists) and fails when $tmp/setmode-fails exists;
# wifi and power are the real ones.
cp "$repo/deploy/helpers/card-lib.sh" "$tmp/lib/card-lib.sh"
cp "$repo/deploy/helpers/wifi.sh" "$tmp/lib/wifi"
cp "$repo/deploy/helpers/power.sh" "$tmp/lib/power"
cat > "$tmp/lib/set-mode" <<EOT
#!/bin/sh
echo "set-mode \$*" >> "$tmp/calls"
[ -e "$tmp/setmode-fails" ] && { echo "set-mode: another action is in progress; try again in a moment" >&2; exit 1; }
[ -e "$tmp/setmode-keeps-bridge" ] || echo inactive > "$tmp/active"
exit 0
EOT
# A stray qFT8 (a process of the user qft8) while $tmp/stray exists; pkill
# -TERM ends it unless $tmp/stray-survives-term exists, -KILL unless
# $tmp/stray-survives-kill does. timeout runs its command; runuser and
# bridge-radio note their call.
printf '#!/bin/sh\ncase "$*" in "-u qft8") echo 999 ;; *) exit 1 ;; esac\n' > "$tmp/bin/id"
printf '#!/bin/sh\n[ "$*" = "-u qft8" ] || exit 2\n[ -e "%s/stray" ]\n' "$tmp" > "$tmp/bin/pgrep"
cat > "$tmp/bin/pkill" <<EOT
#!/bin/sh
echo "pkill \$*" >> "$tmp/calls"
case "\$*" in
  "-TERM -u qft8") [ -e "$tmp/stray-survives-term" ] || /bin/rm -f "$tmp/stray" ;;
  "-KILL -u qft8") [ -e "$tmp/stray-survives-kill" ] || /bin/rm -f "$tmp/stray" ;;
esac
exit 0
EOT
printf '#!/bin/sh\nshift 3\nexec "$@"\n' > "$tmp/bin/timeout"
printf '#!/bin/sh\necho "runuser $*" >> "%s/calls"\nshift 3\nexec "$@"\n' "$tmp" > "$tmp/bin/runuser"
printf '#!/bin/sh\necho "bridge-radio $* $QFT8_RX_COMMAND" >> "%s/calls"\n' "$tmp" > "$tmp/lib/bridge-radio"
# under-clean notes its call with whether the card was writable then, and
# fails when $tmp/under-fails exists.
printf '#!/bin/sh\necho "under-clean $* card=$(cat %s/opts)" >> "%s/calls"\n[ -e "%s/under-fails" ] && { echo "under-clean: /var/log/journal: some entries could not be removed" >&2; exit 1; }\necho "under-clean: /var/log: 1 of cloud-init'"'"'s logs removed"\n' "$tmp" "$tmp" "$tmp" > "$tmp/lib/under-clean"
# ssh-login notes its call with whether the card was writable then. It
# answers as on a card made from the image (0), as on a card set up with the
# installer when $tmp/ssh-owner exists (2, with the helper's words), and
# fails when $tmp/ssh-fails exists.
cat > "$tmp/lib/ssh-login" <<EOT
#!/bin/sh
echo "ssh-login \$* card=\$(cat $tmp/opts)" >> "$tmp/calls"
[ -e "$tmp/ssh-owner" ] && { echo "ssh-login: this card's login is its owner's (it was not made from the image): its SSH is not managed here" >&2; exit 2; }
[ -e "$tmp/ssh-fails" ] && { echo "ssh-login: the password of pi could not be locked" >&2; exit 1; }
exit 0
EOT
chmod 0755 "$tmp/bin/"* "$tmp/lib/"*
export QFT8_STRAY_WAIT=1
export PATH="$tmp/bin:$PATH"
unset LINK705_ROOT LINK705_LIB LINK705_RUN LINK705_CARD_HELD

root="$tmp/root"
conns="$root/etc/NetworkManager/system-connections"
ap="$conns/link705-ap.nmconnection"
netplan="$root/etc/netplan"
share="$root/usr/local/share/link705"
wired=90-NM-aaaaaaaa-1111-2222-3333-444444444444.yaml
wifi_np=90-NM-bbbbbbbb-1111-2222-3333-444444444444.yaml

mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
# listing <dir>: every file, directory and link with its mode, checksum or target.
listing() { (cd "$1" && find . | LC_ALL=C sort | while IFS= read -r p; do
  if [ -L "$p" ]; then echo "$p -> $(readlink "$p")"
  elif [ -f "$p" ]; then echo "$p $(mode "$p") $(shasum -a 256 < "$p" | cut -c1-64)"
  else echo "$p $(mode "$p")"; fi
done); }

# image: a stock system as the card's image has it, with what the reset must
# leave alone: the wired network set in Imager, the login user's keys, the
# home of qft8 (made by the installer's useradd), and a file beside every place
# the reset empties.
image() {
  /bin/rm -rf "$root"
  mkdir -p "$root/etc" "$netplan" "$root/home/pi/.ssh" "$root/etc/ssh" "$root/var/lib/qft8" "$root/var/lib/alsa" \
    "$root/opt/keep" "$root/var/lib/link705/staging-manual" "$root/etc/link705" "$root/etc/NetworkManager/conf.d" "$conns"
  printf '%s\n' 'proc /proc proc defaults 0 0' 'PARTUUID=1234abcd-01 /boot/firmware vfat defaults 0 2' \
    'PARTUUID=1234abcd-02 / ext4 defaults,noatime 0 1' > "$root/etc/fstab"
  printf 'nameserver 192.168.1.1\n' > "$root/etc/resolv.conf"
  printf 'network:\n  version: 2\n  ethernets:\n    NM-aaaaaaaa:\n      dhcp4: true\n' > "$netplan/$wired"
  printf 'network:\n  version: 2\n  ethernets:\n    eth1: {}\n' > "$netplan/60-wired.yaml"
  echo "ssh-ed25519 AAAA pi" > "$root/home/pi/.ssh/authorized_keys"; echo "Port 22" > "$root/etc/ssh/sshd_config"
  echo profile > "$root/var/lib/qft8/.profile"; echo k > "$root/var/lib/qft8/.cache-x"
  echo k > "$root/opt/keep/f"; echo k > "$root/opt/qFT8-v3.39-linux-arm64"
  echo k > "$root/var/lib/link705/staging-manual/qFT8-v3.39-linux-arm64.tar.gz"; echo k > "$root/var/lib/link705/keep"
  echo k > "$root/etc/link705/keep.conf"; echo k > "$root/var/lib/alsa/other.state"
  # Imager's seed files that a reset keeps (the login user and SSH), and
  # cloud-init's own files beside the two that hold the network.
  mkdir -p "$root/boot/firmware" "$root/etc/cloud" "$root/var/lib/cloud/instances/i-0123/sem" "$root/var/lib/cloud/data"
  echo "#cloud-config users: pi" > "$root/boot/firmware/user-data"; echo "instance-id: i-0123" > "$root/boot/firmware/meta-data"
  echo "arm_64bit=1" > "$root/boot/firmware/config.txt"; echo "users: pi" > "$root/var/lib/cloud/instances/i-0123/user-data.txt"
  echo done > "$root/var/lib/cloud/instances/i-0123/sem/config_users"; echo i-0123 > "$root/var/lib/cloud/data/instance-id"
  printf '[connection]\nid=y\n' > "$root/etc/NetworkManager/conf.d/link705-0123456789ab.nmconnection"
}
image
bash "$src/scripts/install-card.sh" --files-only --root "$root" > "$tmp/out" 2> "$tmp/err" || fail "setup: the installer failed: $(cat "$tmp/err")"
[ -f "$ap" ] && [ -f "$root/etc/link705/qft8-bridge.env" ] && [ -f "$root/etc/link705/config.json" ] || fail "setup: the installer made no settings"
listing "$root" > "$tmp/fresh"
cp -Rp "$root" "$tmp/fresh-root"
fresh_card() { /bin/rm -rf "$root"; cp -Rp "$tmp/fresh-root" "$root"; }

# outside: a tree beside the made-up card that no run may touch.
mkdir -p "$tmp/outside/cache/qft8" "$tmp/outside/bridge"
echo keep > "$tmp/outside/cache/qft8/v3.39-x"; echo keep > "$tmp/outside/bridge/password"
printf '[connection]\nid=outside\n' > "$tmp/outside/net.nmconnection"
printf 'network:\n  wifis:\n    x: {}\n' > "$tmp/outside/np.yaml"; echo answered > "$tmp/outside/rc"
listing "$tmp/outside" > "$tmp/outside.list"
outside_kept() { listing "$tmp/outside" | cmp -s - "$tmp/outside.list" || fail "$1: something outside the card changed"; }

# dirty: the card after use: qFT8 installed and updated, the password, a
# password of one's own, the radio check, the settings and config.json
# changed, stored sound levels, two saved networks and a leftover, a Wi-Fi
# network from Imager, and the card's own network renamed.
dirty() {
  local q="$root/opt/qft8" v
  for v in 3.38 3.39; do
    mkdir -p "$q/qFT8-v$v-linux-arm64/qFT8" "$root/var/lib/qft8/.cache/qft8/v$v-0123456789abcdef-aarch64"
    echo p > "$q/qFT8-v$v-linux-arm64/qFT8/qFT8"; chmod 0755 "$q/qFT8-v$v-linux-arm64/qFT8/qFT8"
    : > "$root/var/lib/qft8/.cache/qft8/v$v-0123456789abcdef-aarch64/.extracted_ok"
  done
  ln -s "$q/qFT8-v3.39-linux-arm64/qFT8" "$q/current"; mkdir -p "$q/qFT8-v3.40-linux-arm64.new"
  mkdir -p "$root/var/lib/qft8/.cache/fontconfig" "$root/var/lib/qft8/.qft8-bridge"
  echo f > "$root/var/lib/qft8/.cache/fontconfig/x"; echo h > "$root/var/lib/qft8/.cache/.hidden"
  echo NEWPASS1 > "$root/var/lib/qft8/.qft8-bridge/password"; echo a > "$root/var/lib/qft8/.qft8-bridge/access"
  echo half > "$root/var/lib/link705/staging/qFT8-v3.40-linux-arm64.tar.gz"
  echo "QFT8_BRIDGE_PASSWORD=my-own-pass-1" > "$root/etc/link705/bridge-password.env"
  echo answered > "$root/etc/link705/radio-check"
  printf 'QFT8_TX_VOLUME=10\nQFT8_CAT_DEVICE=/dev/serial/by-id/usb-x\n' >> "$root/etc/link705/qft8-bridge.env"
  echo '{"cat_device": "/dev/serial/by-id/usb-x"}' > "$root/etc/link705/config.json"; chmod 600 "$root/etc/link705/config.json"
  echo 'state.Device {}' > "$root/var/lib/alsa/asound.state"
  echo Device > "$root/etc/link705/sound-saved"
  echo client > "$root/etc/link705/wifi-mode"
  printf '[connection]\nid=link705-wifi-0123456789ab\n' > "$conns/link705-0123456789ab.nmconnection"
  printf '[connection]\nid=link705-wifi-ba9876543210\n' > "$conns/link705-ba9876543210.nmconnection"
  cp "$conns/link705-0123456789ab.nmconnection" "$conns/link705-0123456789ab.nmconnection~"
  printf 'network:\n  version: 2\n  wifis:\n    NM-bbbbbbbb:\n      access-points:\n        "HomeWiFi": {}\n' > "$netplan/$wifi_np"
  sed 's/^ssid=.*/ssid=77;121;/; s/^psk=.*/psk=correct horse/' "$ap" > "$tmp/ap" && cat "$tmp/ap" > "$ap"
  # Imager's network, in its seed file and in cloud-init's copies of it.
  printf 'network:\n  wifis:\n    wlan0:\n      access-points:\n        "HomeWiFi":\n          password: "correct horse"\n' > "$root/boot/firmware/network-config"
  chmod 755 "$root/boot/firmware/network-config"
  echo '{"wifis": {"HomeWiFi": "correct horse"}}' > "$root/var/lib/cloud/instances/i-0123/network-config.json"
  echo 'pickle correct horse' > "$root/var/lib/cloud/instances/i-0123/obj.pkl"
  # Networks under other names: Imager's older file, a name with a space, and
  # anything else lying there; a Wi-Fi netplan file of another name.
  printf '[wifi]\nssid=HomeWiFi\npsk=correct horse\n' > "$conns/preconfigured.nmconnection"
  printf '[wifi]\nssid=Home WiFi\n' > "$conns/Home WiFi.nmconnection"
  printf '[connection]\nid=other\n' > "$conns/other.nmconnection"; printf 'x\n' > "$conns/xlink705-0123456789ab.nmconnection"
  printf 'x\n' > "$conns/notes.txt"
  printf 'network:\n  version: 2\n  wifis:\n    wlan0: {}\n' > "$netplan/50-cloud-init.yaml"
  # Half-written settings, left by a power cut in write_atomic.
  echo "QFT8_BRIDGE_PASSWORD=my-own-pass-1" > "$root/etc/link705/bridge-password.env.Ab12Cd"
  echo "QFT8_TX_VOLUME=10" > "$root/etc/link705/qft8-bridge.env.Xy34Zz"; echo '{"x": 1}' > "$root/etc/link705/config.json.Qq11Ww"
}
reset_run() {
  /bin/rm -rf "$tmp/run" "$tmp/fetch-busy" "$tmp/radio-busy" "$tmp/ro-fails" "$tmp/setmode-fails" "$tmp/setmode-keeps-bridge" \
    "$tmp/boot-opts" "$tmp/boot-rw-fails" "$tmp/rm-fails" "$tmp/radio-busy-later" "$tmp/radio-n" "$tmp/stray" "$tmp/stray-survives-term" "$tmp/stray-survives-kill" \
    "$tmp/under-fails" "$tmp/ssh-owner" "$tmp/ssh-fails"
  : > "$tmp/calls"; echo ro > "$tmp/opts"; echo active > "$tmp/active"
}
run() { LINK705_ROOT="$root" LINK705_LIB="$tmp/lib" LINK705_RUN="$tmp/run" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; rc=$?; }
# run_boot: run, with the boot partition's mount point given (the tests' way
# to reach the remount of /boot/firmware; without it a made-up root mounts nothing).
run_boot() { LINK705_BOOT=/boot/firmware LINK705_ROOT="$root" LINK705_LIB="$tmp/lib" LINK705_RUN="$tmp/run" bash "$script" "$@" >"$tmp/out" 2>"$tmp/err"; rc=$?; }
line_of() { grep -n -E "$1" "$tmp/calls" | head -1 | cut -d: -f1; }
last_of() { grep -n -E "$1" "$tmp/calls" | tail -1 | cut -d: -f1; }
calls() { tr '\n' '|' < "$tmp/calls"; }
untouched() {
  listing "$root" > "$tmp/now"
  cmp -s "$tmp/now" "$tmp/before" || fail "$1: the card changed: $(diff "$tmp/before" "$tmp/now" | head -20)"
  grep -q -E '^(rm|mv|mount|chown|systemd-run) ' "$tmp/calls" && fail "$1: something was done: $(calls)"
  outside_kept "$1"
}

# --- the reset of a used card ---

fresh_card; dirty; reset_run
run RESET
[ "$rc" -eq 0 ] || fail "reset: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "reset: said on stderr: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/out")" = "factory-reset: done; the card restarts as Link-705" ] || fail "reset: last line: $(tail -n 1 "$tmp/out")"
grep -q -x 'factory-reset: qFT8 removed' "$tmp/out" || fail "reset: no line for qFT8: $(cat "$tmp/out")"
[ "$(grep -c '^factory-reset: ' "$tmp/out")" -ge 7 ] || fail "reset: not one line per step: $(cat "$tmp/out")"
listing "$root" > "$tmp/after"
# What the reset leaves that a fresh install does not have: the two
# directories qFT8 made, emptied (their owner is qFT8's, kept as it was).
extra=$(LC_ALL=C comm -13 "$tmp/fresh" "$tmp/after" | sed 's/ [0-7]*$//' | tr '\n' '|')
missing=$(LC_ALL=C comm -23 "$tmp/fresh" "$tmp/after" | tr '\n' '|')
[ -z "$missing" ] || fail "reset: different from a fresh install, or missing: $missing (has: $(LC_ALL=C comm -13 "$tmp/fresh" "$tmp/after" | tr '\n' '|'))"
[ "$extra" = "./opt/qft8|./var/lib/qft8/.cache|" ] || fail "reset: more than a fresh install has: $extra"
ok "a used card after the reset is, file by file (contents, modes, links), the card a fresh install makes on the same system, but for the two empty directories qFT8 made; the wired netplan file, the keys, and everything beside the places emptied are kept"

cmp -s "$root/etc/link705/qft8-bridge.env" "$repo/deploy/qft8-bridge.env.example" || fail "reset: the settings are not the shipped example"
cmp -s "$root/etc/link705/config.json" "$repo/deploy/config.example.json" || fail "reset: config.json is not the shipped example"
[ "$(mode "$root/etc/link705/qft8-bridge.env")" = 644 ] && [ "$(mode "$root/etc/link705/config.json")" = 640 ] || fail "reset: settings modes $(mode "$root/etc/link705/qft8-bridge.env") $(mode "$root/etc/link705/config.json")"
grep -q -E "^chown root:root $root/etc/link705/qft8-bridge\.env\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: the settings were not given to root:root: $(grep '^chown' "$tmp/calls")"
grep -q -E "^chown root:link705 $root/etc/link705/config\.json\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: config.json was not given to root:link705: $(grep '^chown' "$tmp/calls")"
grep -q -E "^chown root:root $root/etc/link705/sound-saved\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: sound-saved was not given to root:root: $(grep '^chown' "$tmp/calls")"
[ "$(grep -c '^chown ' "$tmp/calls")" = 3 ] || fail "reset: other chowns: $(grep '^chown' "$tmp/calls")"
grep -q -x 'ssid=76;105;110;107;45;55;48;53;' "$ap" && grep -q -x 'psk=abcdefgh' "$ap" || fail "reset: the card's own network is not Link-705 with abcdefgh: $(cat "$ap")"
[ "$(cat "$netplan/$wired")" = "$(cat "$tmp/fresh-root/etc/netplan/$wired")" ] || fail "reset: the wired network changed"
outside_kept reset
for f in boot/firmware/network-config var/lib/cloud/instances/i-0123/network-config.json var/lib/cloud/instances/i-0123/obj.pkl \
  etc/NetworkManager/system-connections/preconfigured.nmconnection "etc/NetworkManager/system-connections/Home WiFi.nmconnection" \
  etc/netplan/50-cloud-init.yaml etc/link705/bridge-password.env.Ab12Cd etc/link705/qft8-bridge.env.Xy34Zz etc/link705/config.json.Qq11Ww; do
  [ ! -e "$root/$f" ] || fail "reset: $f is left"
done
for f in boot/firmware/user-data boot/firmware/meta-data etc/cloud/cloud-init.disabled var/lib/cloud/instances/i-0123/user-data.txt \
  var/lib/cloud/data/instance-id etc/netplan/60-wired.yaml; do
  cmp -s "$root/$f" "$tmp/fresh-root/$f" || fail "reset: $f changed or is gone"
done
grep -r -l -F 'correct horse' "$root" && fail "reset: the Wi-Fi password is still on the card"
grep -q -x 'factory-reset: netplan file removed: 50-cloud-init.yaml' "$tmp/out" || fail "reset: the netplan file is not named: $(cat "$tmp/out")"
grep -q -x "factory-reset: netplan file removed: $wifi_np" "$tmp/out" || fail "reset: the Imager netplan file is not named"
grep -q -x 'factory-reset: 8 files of saved networks removed' "$tmp/out" || fail "reset: the count of network files: $(cat "$tmp/out")"
grep -q -i 'home' "$tmp/out" "$tmp/err" && fail "reset: a network's name was printed"
grep -q -E '^(mount|findmnt) .*/boot' "$tmp/calls" && fail "reset: the boot partition was remounted under a made-up root: $(calls)"
ok "Imager's seed file and cloud-init's two copies, every file in NetworkManager's directory but the own one (whatever its name), every netplan file with wifis: and half-written settings are gone; user-data, meta-data, cloud-init.disabled and the rest of /var/lib/cloud are kept; no copy of the password is left anywhere; netplan names and the count of network files are said, never a network's name"

[ ! -e "$root/etc/link705/wifi-mode" ] || fail "reset: the Wi-Fi page's switch is still on '$(cat "$root/etc/link705/wifi-mode")'"
ok "the Wi-Fi page's switch (wifi-mode) is removed: the card is an Access Point again"

[ -f "$root/etc/link705/sound-saved" ] && [ ! -s "$root/etc/link705/sound-saved" ] && [ "$(mode "$root/etc/link705/sound-saved")" = 644 ] ||
  fail "reset: the saved sound devices are not an empty file, 0644: $(cat "$root/etc/link705/sound-saved" 2>&1)"
grep -q -x 'factory-reset: stored sound levels removed' "$tmp/out" || fail "reset: no line for the sound step: $(cat "$tmp/out")"
# An empty list of another mode is made 0644 root:root too.
fresh_card; dirty; reset_run; : > "$root/etc/link705/sound-saved"; chmod 600 "$root/etc/link705/sound-saved"
run RESET
[ "$(mode "$root/etc/link705/sound-saved")" = 644 ] && [ ! -s "$root/etc/link705/sound-saved" ] || fail "reset, an empty sound-saved at 0600: mode $(mode "$root/etc/link705/sound-saved")"
grep -q -E "^chown root:root $root/etc/link705/sound-saved\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset, an empty sound-saved at 0600: not given to root:root"
ok "the stored sound levels are removed and the list of devices saved by the owner (sound-saved) is emptied, as a fresh install has it: every USB sound device gets the card's defaults again"

cmp -s "$root/usr/local/share/link705/version" "$tmp/fresh-root/usr/local/share/link705/version" || fail "reset: the card's version file changed"
ok "the card's version file (/usr/local/share/link705/version) is byte for byte the same after a reset: it is software, not a setting"
ok "the settings are byte for byte the factory copies, 0644 root:root and 0640 root:link705, as the installer makes them; the card's own network is Link-705 with abcdefgh"

# The order: standby before anything is removed; Wi-Fi after everything else;
# the card's own network written after the Wi-Fi removals; closed before the restart.
[ "$(line_of '^flock -n 7$')" -lt "$(line_of '^set-mode standby$')" ] || fail "order: qFT8's lock not taken before standby: $(calls)"
[ "$(line_of '^set-mode standby$')" -lt "$(line_of '^mount -o remount,rw')" ] || fail "order: the card opened before standby: $(calls)"
[ "$(line_of '^mount -o remount,rw')" -lt "$(line_of '^rm ')" ] || fail "order: removed before the card was opened: $(calls)"
first_wifi=$(line_of '^rm .*(system-connections|netplan)/')
# The Wi-Fi page's switch (wifi-mode) is part of the Wi-Fi step.
last_other=$(grep -n -E '^rm ' "$tmp/calls" | grep -v -E 'system-connections|netplan|/etc/link705/wifi-mode$' | tail -1 | cut -d: -f1)
[ -n "$first_wifi" ] && [ "$last_other" -lt "$first_wifi" ] || fail "order: Wi-Fi was not removed last: $(calls)"
grep -q -E "^rm .*(qft8|staging|alsa|link705/(bridge-password|radio-check))" "$tmp/calls" || fail "order: no other removal was noted: $(calls)"
ap_written=$(line_of "^mv .*link705-ap\\.nmconnection\\.[A-Za-z0-9]+ $ap\$")
[ -n "$ap_written" ] && [ "$ap_written" -gt "$(last_of '^rm ')" ] || fail "order: the card's own network was not written after the removals: $(calls)"
[ "$(line_of '^mount -o remount,ro')" -gt "$ap_written" ] || fail "order: the card closed before the Wi-Fi step: $(calls)"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "order: the restart is not the last call: $(calls)"
[ "$(line_of '^systemd-run')" -gt "$(line_of '^mount -o remount,ro')" ] || fail "order: restarted before the card was closed"
[ "$(cat "$tmp/opts")" = ro ] || fail "reset: card left writable"
grep -q -E '^(nmcli|systemctl (reload|restart|stop|start|disable|enable))' "$tmp/calls" && fail "reset: a network reload or a unit change of its own: $(calls)"
grep -q -E '^(rm|mv) .*'"$tmp/outside" "$tmp/calls" && fail "reset: a path outside the card was given to rm or mv"
grep -q -E '^rm .*link705-ap\.nmconnection$' "$tmp/calls" && fail "reset: the card's own network file was removed: $(grep '^rm' "$tmp/calls")"
ok "the order: qFT8's lock, standby, the card opened, qFT8, settings and sound removed, Wi-Fi last, the card's own network written, the card closed, then the restart asked for two seconds later (power's way), and nothing after it; no nmcli reload"

# The first boot's files under the in-memory mounts: a step of its own, with
# the card open, after the sound levels and before the Wi-Fi step.
[ "$(grep -c '^under-clean' "$tmp/calls")" -eq 1 ] || fail "under-clean: not called once: $(calls)"
grep -q -x 'under-clean  card=rw' "$tmp/calls" || fail "under-clean: not called with the card open: $(grep '^under-clean' "$tmp/calls")"
[ "$(line_of '^under-clean')" -gt "$(line_of '^rm .*asound\.state')" ] || fail "under-clean: before the sound levels: $(calls)"
[ "$(line_of '^under-clean')" -lt "$first_wifi" ] || fail "under-clean: not before the Wi-Fi step: $(calls)"
grep -q -x 'factory-reset: the first boot.s logs and NetworkManager.s state under the in-memory mounts removed' "$tmp/out" || fail "under-clean: no line for the step: $(cat "$tmp/out")"
grep -q -x "under-clean: /var/log: 1 of cloud-init's logs removed" "$tmp/out" || fail "under-clean: its count is not shown: $(cat "$tmp/out")"
ok "the first boot's logs and NetworkManager's state under the in-memory mounts (under-clean): a step of its own, once, with the card open, after the sound levels and before Wi-Fi; its counts and the step's line said"

# The SSH login of a card made from the image: off again, a step of its own
# with the card open, before the Wi-Fi step.
[ "$(grep -c '^ssh-login' "$tmp/calls")" -eq 1 ] || fail "ssh-login: not called once: $(calls)"
grep -q -x 'ssh-login reset card=rw' "$tmp/calls" || fail "ssh-login: not 'reset' with the card open: $(grep '^ssh-login' "$tmp/calls")"
[ "$(line_of '^ssh-login')" -gt "$(line_of '^under-clean')" ] || fail "ssh-login: before under-clean: $(calls)"
[ "$(line_of '^ssh-login')" -lt "$first_wifi" ] || fail "ssh-login: not before the Wi-Fi step: $(calls)"
grep -q -x "factory-reset: SSH is off and its login's password is locked, as the image ships: a new password can be generated" "$tmp/out" || fail "ssh-login: no line for the step: $(cat "$tmp/out")"
ok "a card made from the image: SSH switched off and its password locked (ssh-login reset), once, with the card open, before Wi-Fi; the step's line said"

fresh_card; dirty; reset_run; : > "$tmp/ssh-owner"
run RESET
[ "$rc" -eq 0 ] || fail "owner's login: exit $rc: $(cat "$tmp/err")"
grep -q -x "factory-reset: the SSH login is the owner's (the card was not made from the image): left as it is" "$tmp/out" || fail "owner's login: not said: $(cat "$tmp/out")"
[ ! -s "$tmp/err" ] || fail "owner's login: something on standard error: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/out")" = "factory-reset: done; the card restarts as Link-705" ] || fail "owner's login: last line: $(tail -n 1 "$tmp/out")"
ok "a card set up with the installer (ssh-login refuses, exit 2): the owner's SSH is left as it is, said, no failure, nothing on standard error"

fresh_card; dirty; reset_run; : > "$tmp/ssh-fails"
run RESET
[ "$rc" -eq 1 ] || fail "ssh-login fails: exit $rc"
grep -q -x 'ssh-login: the password of pi could not be locked' "$tmp/err" || fail "ssh-login fails: the helper's words are not shown: $(cat "$tmp/err")"
grep -q -x "factory-reset: failed: SSH was not switched off, or its login's password not locked" "$tmp/err" || fail "ssh-login fails: not said: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "ssh-login fails: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$conns/preconfigured.nmconnection" ] && grep -q -x 'psk=abcdefgh' "$ap" || fail "ssh-login fails: the Wi-Fi step was not done"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "ssh-login fails: no restart: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "ssh-login fails: card left writable"
ok "ssh-login that fails: counted, its words and the step's said, the Wi-Fi step still done, the card closed and restarted"

fresh_card; dirty; reset_run; : > "$tmp/under-fails"
run RESET
[ "$rc" -eq 1 ] || fail "under-clean fails: exit $rc"
grep -q 'factory-reset: failed: .*in-memory mounts' "$tmp/err" || fail "under-clean fails: not said: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "under-clean fails: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$conns/preconfigured.nmconnection" ] && grep -q -x 'psk=abcdefgh' "$ap" || fail "under-clean fails: the Wi-Fi step was not done"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "under-clean fails: no restart: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "under-clean fails: card left writable"
ok "under-clean that fails: counted, said, the Wi-Fi step still done, the card closed and restarted"

# The image's first boot records the default login (image/link705-firstboot.sh):
# a reset keeps users, so it keeps that file too, for the Main page's warning.
fresh_card; dirty; reset_run
printf 'user=pi\nhash=%s\n' '$y$j9T$madeup$madeup' > "$root/etc/link705/default-login"; chmod 600 "$root/etc/link705/default-login"
cp -p "$root/etc/link705/default-login" "$tmp/default-login.before"
run RESET
[ "$rc" -eq 0 ] || fail "default-login: exit $rc: $(cat "$tmp/err")"
cmp -s "$root/etc/link705/default-login" "$tmp/default-login.before" || fail "default-login: changed or removed by the reset"
[ "$(mode "$root/etc/link705/default-login")" = 600 ] || fail "default-login: mode $(mode "$root/etc/link705/default-login")"
ok "the image's record of its default login (/etc/link705/default-login) is byte for byte the same after a reset, 0600: a reset keeps users; the removal of half-written <file>.XXXXXX leftovers does not match it"

# A fresh card: nothing to do, nothing changed.
fresh_card; reset_run
run RESET
[ "$rc" -eq 0 ] || fail "fresh: exit $rc: $(cat "$tmp/err")"
listing "$root" | cmp -s - "$tmp/fresh" || fail "fresh: the card changed: $(listing "$root" | diff "$tmp/fresh" - | head)"
ok "a reset of a fresh card leaves it as it is (nothing made, nothing missing)"

# --- a stray qFT8 ---

fresh_card; dirty; reset_run
run RESET
[ "$rc" -eq 0 ] && ! grep -q -E '^(pkill|runuser|bridge-radio)' "$tmp/calls" || fail "no stray: rc $rc, calls $(calls)"
fresh_card; dirty; reset_run; echo 'QFT8_RX_COMMAND=RX;' >> "$root/etc/link705/qft8-bridge.env"; : > "$tmp/stray"
run RESET
[ "$rc" -eq 0 ] || fail "a stray: exit $rc: $(cat "$tmp/err")"
[ "$(grep -E '^(pkill|bridge-radio)' "$tmp/calls" | tr '\n' '|')" = "pkill -TERM -u qft8|bridge-radio rx RX;|" ] || fail "a stray: $(calls)"
[ "$(line_of '^bridge-radio')" -lt "$(line_of '^rm .*/opt/qft8/')" ] || fail "a stray: qFT8 removed before it was ended: $(calls)"
fresh_card; dirty; reset_run; : > "$tmp/stray"; : > "$tmp/stray-survives-term"; : > "$tmp/stray-survives-kill"
run RESET
[ "$rc" -eq 1 ] || fail "a stray that survives: exit $rc"
[ -L "$root/opt/qft8/current" ] && [ -f "$root/var/lib/qft8/.qft8-bridge/password" ] && [ -n "$(ls -A "$root/var/lib/qft8/.cache")" ] || fail "a stray that survives: qFT8's files were removed"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "a stray that survives: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$conns/preconfigured.nmconnection" ] && [ ! -e "$root/etc/link705/bridge-password.env" ] || fail "a stray that survives: the other steps were not done"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "a stray that survives: no restart"
ok "a stray process of the user qft8: ended with TERM before qFT8's files go, and the radio returned to receive once; none, nothing done; one that survives KILL: qFT8's files are kept, the step counted, the rest done, restarted"

# --- the boot partition, a separate read-only mount on the card ---

boot_calls() { grep -E '^mount .*/boot/firmware$' "$tmp/calls" | tr '\n' '|'; }
fresh_card; dirty; reset_run; echo ro,relatime > "$tmp/boot-opts"
run_boot RESET
[ "$rc" -eq 0 ] || fail "boot ro: exit $rc: $(cat "$tmp/err")"
[ ! -e "$root/boot/firmware/network-config" ] || fail "boot ro: network-config is left"
[ "$(boot_calls)" = "mount -o remount,rw /boot/firmware|mount -o remount,ro /boot/firmware|" ] || fail "boot ro: boot mounts: $(boot_calls)"
[ "$(cat "$tmp/boot-opts")" = ro ] || fail "boot ro: the partition was left writable"
rw_at=$(line_of '^mount -o remount,rw /boot/firmware$'); ro_at=$(line_of '^mount -o remount,ro /boot/firmware$')
gone_at=$(line_of '^rm .*/boot/firmware/network-config$')
[ "$rw_at" -lt "$gone_at" ] && [ "$gone_at" -lt "$ro_at" ] || fail "boot ro: not opened just for the removal: $(calls)"
[ "$ro_at" -lt "$(line_of "^mv .*link705-ap")" ] || fail "boot ro: the seed file was not removed before the card's own network was written"
fresh_card; dirty; reset_run; echo rw,relatime > "$tmp/boot-opts"
run_boot RESET
[ "$rc" -eq 0 ] && [ -z "$(boot_calls)" ] && [ "$(cat "$tmp/boot-opts")" = rw,relatime ] || fail "boot rw: rc $rc, mounts $(boot_calls)"
[ ! -e "$root/boot/firmware/network-config" ] || fail "boot rw: network-config is left"
fresh_card; dirty; reset_run
run_boot RESET
[ "$rc" -eq 0 ] && [ -z "$(boot_calls)" ] && [ ! -e "$root/boot/firmware/network-config" ] || fail "boot not separate: rc $rc, mounts $(boot_calls)"
ok "the seed file on a separate read-only boot partition: the partition writable just for its removal, then read-only again; a writable one or one that is not a separate mount is not remounted"

fresh_card; dirty; reset_run; echo ro,relatime > "$tmp/boot-opts"; : > "$tmp/boot-rw-fails"
run_boot RESET
[ "$rc" -eq 1 ] || fail "boot cannot be opened: exit $rc"
[ -e "$root/boot/firmware/network-config" ] || fail "boot cannot be opened: removed all the same"
grep -q '/boot/firmware' "$tmp/err" || fail "boot cannot be opened: not said: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "boot cannot be opened: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$conns/preconfigured.nmconnection" ] || fail "boot cannot be opened: the rest of the Wi-Fi step was not done"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "boot cannot be opened: no restart"
fresh_card; dirty; reset_run; echo ro,relatime > "$tmp/boot-opts"; echo boot/firmware/network-config > "$tmp/rm-fails"
run_boot RESET
[ "$rc" -eq 1 ] || fail "boot removal fails: exit $rc"
[ "$(boot_calls)" = "mount -o remount,rw /boot/firmware|mount -o remount,ro /boot/firmware|" ] || fail "boot removal fails: boot mounts: $(boot_calls)"
[ "$(cat "$tmp/boot-opts")" = ro ] || fail "boot removal fails: the partition was left writable"
ok "a boot partition that cannot be made writable, or a removal that fails there: the step counted, the partition put back read-only, the rest done, restarted"

fresh_card; dirty; reset_run; echo ro,relatime > "$tmp/boot-opts"
/bin/rm "$root/boot/firmware/network-config"; ln -s "$tmp/outside/np.yaml" "$root/boot/firmware/network-config"
/bin/rm -rf "$root/var/lib/cloud/instances/i-0123"; mkdir -p "$tmp/outside4"; echo keep > "$tmp/outside4/network-config.json"
ln -s "$tmp/outside4" "$root/var/lib/cloud/instances/i-0123"
run_boot RESET
[ "$rc" -eq 1 ] || fail "seed links: exit $rc"
outside_kept "seed links"; [ "$(cat "$tmp/outside4/network-config.json")" = keep ] || fail "seed links: removed through the instance link"
[ -L "$root/boot/firmware/network-config" ] && [ -L "$root/var/lib/cloud/instances/i-0123" ] || fail "seed links: a link was removed"
[ -z "$(boot_calls)" ] || fail "seed links: the boot partition was remounted for a link: $(boot_calls)"
/bin/rm -rf "$tmp/outside4"
fresh_card; dirty; reset_run
/bin/rm -rf "$root/var/lib/cloud/instances"; mkdir -p "$tmp/outside5/i-9"; echo keep > "$tmp/outside5/i-9/obj.pkl"
ln -s "$tmp/outside5" "$root/var/lib/cloud/instances"
run RESET
[ "$rc" -eq 1 ] && [ "$(cat "$tmp/outside5/i-9/obj.pkl")" = keep ] || fail "instances a link: rc $rc or removed through it"
/bin/rm -rf "$tmp/outside5"
ok "links in place of network-config, an instance directory or the instances directory: not followed, not remounted for, counted"

# --- refused, nothing touched ---

for args in "" "reset" "RESET x" " RESET" "RESET "; do
  fresh_card; dirty; reset_run; listing "$root" > "$tmp/before"
  if [ -z "$args" ]; then run; elif [ "$args" = "RESET x" ]; then run RESET x; else run "$args"; fi
  [ "$rc" -eq 2 ] || fail "args '$args': exit $rc"
  [ -s "$tmp/err" ] || fail "args '$args': nothing said"
  [ ! -s "$tmp/calls" ] || fail "args '$args': called $(calls)"
  untouched "args '$args'"
done
ok "no argument, reset, RESET x, ' RESET', 'RESET ': exit 2, said, nothing called, nothing touched"

for what in "qFT8's lock:fetch-busy" "the radio lock:radio-busy"; do
  fresh_card; dirty; reset_run; listing "$root" > "$tmp/before"; : > "$tmp/${what#*:}"
  run RESET
  [ "$rc" -eq 1 ] || fail "${what%%:*} taken: exit $rc"
  [ "$(cat "$tmp/err")" = "factory-reset: another action is in progress; try again in a moment" ] || fail "${what%%:*} taken: said '$(cat "$tmp/err")'"
  grep -q '^set-mode' "$tmp/calls" && fail "${what%%:*} taken: set-mode was run"
  untouched "${what%%:*} taken"
done
ok "with qFT8's lock or the radio lock held by another: exit 1, its message, before anything is changed"

for what in "set-mode fails:setmode-fails" "the bridge still runs:setmode-keeps-bridge"; do
  fresh_card; dirty; reset_run; listing "$root" > "$tmp/before"; : > "$tmp/${what#*:}"
  run RESET
  [ "$rc" -eq 1 ] || fail "${what%%:*}: exit $rc"
  grep -q -x 'set-mode standby' "$tmp/calls" || fail "${what%%:*}: set-mode not run"
  grep -q 'nothing was removed' "$tmp/err" || fail "${what%%:*}: not said: $(cat "$tmp/err")"
  untouched "${what%%:*}"
done
ok "when the bridge cannot be stopped (set-mode fails, or it still runs): exit 1, nothing removed, no restart"

fresh_card; dirty; reset_run; listing "$root" > "$tmp/before"; : > "$tmp/radio-busy-later"
run RESET
[ "$rc" -eq 1 ] || fail "radio lock taken after standby: exit $rc"
[ "$(cat "$tmp/err")" = "factory-reset: another action is in progress; try again in a moment; the bridge was switched off" ] || fail "radio lock taken after standby: said '$(cat "$tmp/err")'"
listing "$root" | cmp -s - "$tmp/before" || fail "radio lock taken after standby: the card changed"
ok "the radio lock taken by another action after standby: exit 1, and the message says the bridge was switched off"

# --- a step that fails ---

fresh_card; dirty; reset_run; /bin/rm "$share/config.example.json"
cp "$root/etc/link705/config.json" "$tmp/config.dirty"
run RESET
[ "$rc" -eq 1 ] || fail "no factory copy: exit $rc"
cmp -s "$root/etc/link705/config.json" "$tmp/config.dirty" || fail "no factory copy: config.json was changed"
cmp -s "$root/etc/link705/qft8-bridge.env" "$repo/deploy/qft8-bridge.env.example" || fail "no factory copy: the settings were not replaced"
grep -q -F "$share/config.example.json" "$tmp/err" || fail "no factory copy: not named: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "no factory copy: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$root/opt/qft8/current" ] && [ ! -e "$conns/link705-0123456789ab.nmconnection" ] && [ ! -e "$root/var/lib/alsa/asound.state" ] || fail "no factory copy: the other steps were not done"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "no factory copy: no restart: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "no factory copy: card left writable"
outside_kept "no factory copy"
ok "a missing factory copy: that file left as it is, said, the other steps done, exit 1 with the count, the card closed and restarted all the same"

fresh_card; dirty; reset_run; : > "$tmp/ro-fails"
run RESET
[ "$rc" -eq 1 ] || fail "close fails: exit $rc"
grep -q 'read-only' "$tmp/err" || fail "close fails: not said: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "close fails: last line: $(tail -n 1 "$tmp/err")"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "close fails: no restart"
ok "a card that cannot be made read-only again: said, counted, restarted all the same"

fresh_card; dirty; reset_run; /bin/rm "$ap"; ln -s "$tmp/outside/net.nmconnection" "$ap"
run RESET
[ "$rc" -eq 1 ] || fail "own network a link: exit $rc"
outside_kept "own network a link"; [ -L "$ap" ] || fail "own network a link: written through or replaced"
grep -q -F "$ap" "$tmp/err" || fail "own network a link: not named: $(cat "$tmp/err")"
ok "a symbolic link in place of the card's own network file is refused as a directory is: not written through, named, counted"

fresh_card; dirty; reset_run; echo rw > "$tmp/opts"
run RESET
[ "$rc" -eq 0 ] || fail "writable card: exit $rc: $(cat "$tmp/err")"
grep -q -x 'factory-reset: the card was writable before the reset and stays writable until the restart' "$tmp/out" || fail "writable card: not said: $(cat "$tmp/out")"
grep -q 'read-only again' "$tmp/out" && fail "writable card: says read-only again"
fresh_card; dirty; reset_run
run RESET
grep -q -x 'factory-reset: the card is read-only again' "$tmp/out" || fail "read-only card: not said: $(cat "$tmp/out")"
ok "the line after the close says read-only again only when the card is; a card writable before the reset is said to stay writable until the restart"

# --- symbolic links and directories where files are expected ---

fresh_card; dirty; reset_run
ln -s "$tmp/outside/net.nmconnection" "$conns/link705-cccccccccccc.nmconnection"
ln -s "$tmp/outside/np.yaml" "$netplan/90-NM-cccccccc-1111-2222-3333-444444444444.yaml"
/bin/rm -rf "$root/var/lib/qft8/.cache" "$root/var/lib/qft8/.qft8-bridge"
ln -s "$tmp/outside/cache" "$root/var/lib/qft8/.cache"; ln -s "$tmp/outside/bridge" "$root/var/lib/qft8/.qft8-bridge"
/bin/rm "$root/etc/link705/radio-check"; ln -s "$tmp/outside/rc" "$root/etc/link705/radio-check"
/bin/rm "$root/var/lib/alsa/asound.state"; mkdir "$root/var/lib/alsa/asound.state"; echo s > "$root/var/lib/alsa/asound.state/x"
run RESET
[ "$rc" -eq 1 ] || fail "links: exit $rc"
outside_kept links
for l in "$conns/link705-cccccccccccc.nmconnection" "$netplan/90-NM-cccccccc-1111-2222-3333-444444444444.yaml" \
  "$root/var/lib/qft8/.cache" "$root/var/lib/qft8/.qft8-bridge" "$root/etc/link705/radio-check"; do
  [ -L "$l" ] || fail "links: $l is no longer the link"
  grep -q -F "$l" "$tmp/err" || fail "links: $l is not named: $(cat "$tmp/err")"
done
[ -f "$root/var/lib/alsa/asound.state/x" ] || fail "links: a directory where a file is expected was removed"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 4 steps failed; the card restarts" ] || fail "links: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$conns/link705-0123456789ab.nmconnection" ] && [ ! -e "$netplan/$wifi_np" ] && [ ! -e "$root/opt/qft8/current" ] || fail "links: the plain files were not removed"
grep -q -x 'ssid=76;105;110;107;45;55;48;53;' "$ap" || fail "links: the card's own network was not written"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "links: no restart"
ok "a symbolic link where a saved network, a netplan file, .cache, .qft8-bridge or radio-check is expected, and a directory where asound.state is: not followed, left, named, counted (4 steps); the rest done; restarted"

fresh_card; dirty; reset_run
# The directories that hold the files the reset removes, links to elsewhere.
mkdir -p "$tmp/outside3/conns" "$tmp/outside3/netplan" "$tmp/outside3/alsa" "$tmp/outside3/link705"
echo x > "$tmp/outside3/conns/link705-0123456789ab.nmconnection"; echo x > "$tmp/outside3/conns/link705-ap.nmconnection"
printf 'network:\n  wifis:\n    x: {}\n' > "$tmp/outside3/netplan/$wifi_np"; echo x > "$tmp/outside3/alsa/asound.state"
echo x > "$tmp/outside3/link705/radio-check"; echo x > "$tmp/outside3/link705/qft8-bridge.env"
listing "$tmp/outside3" > "$tmp/outside3.list"
/bin/rm -rf "$conns" "$netplan" "$root/var/lib/alsa"
ln -s "$tmp/outside3/conns" "$conns"; ln -s "$tmp/outside3/netplan" "$netplan"; ln -s "$tmp/outside3/alsa" "$root/var/lib/alsa"
/bin/rm -rf "$root/etc/link705"; ln -s "$tmp/outside3/link705" "$root/etc/link705"
run RESET
[ "$rc" -eq 1 ] || fail "directory links: exit $rc"
listing "$tmp/outside3" | cmp -s - "$tmp/outside3.list" || fail "directory links: something under a linked directory changed: $(listing "$tmp/outside3" | diff "$tmp/outside3.list" -)"
for l in "$conns" "$netplan" "$root/var/lib/alsa" "$root/etc/link705"; do
  [ -L "$l" ] || fail "directory links: $l is no longer the link"
  grep -q -F "$l" "$tmp/err" || fail "directory links: $l is not named: $(cat "$tmp/err")"
done
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 3 steps failed; the card restarts" ] || fail "directory links: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$root/opt/qft8/current" ] || fail "directory links: qFT8 was not removed"
/bin/rm -rf "$tmp/outside3"
ok "the directory of the settings, the saved networks, netplan or the sound levels a symbolic link: nothing under it removed or written, named, counted (3 steps); qFT8 still removed"

fresh_card; dirty; reset_run
/bin/rm -rf "$root/opt/qft8"; mkdir -p "$tmp/outside2/qFT8-v3.39-linux-arm64"; ln -s "$tmp/outside2" "$root/opt/qft8"
run RESET
[ "$rc" -eq 1 ] || fail "/opt/qft8 a link: exit $rc"
[ -d "$tmp/outside2/qFT8-v3.39-linux-arm64" ] || fail "/opt/qft8 a link: removed through it"
[ -L "$root/opt/qft8" ] || fail "/opt/qft8 a link: the link was removed"
/bin/rm -rf "$tmp/outside2"
ok "/opt/qft8 a symbolic link: nothing under it removed, counted"

# --- it opens no serial port and sends the radio nothing ---
grep -q -E 'benchprobe|/dev/(tty|serial)|bridge-radio' "$script" && fail "the reset names a serial port or a radio program"
ok "the reset names no serial port and no radio program"
