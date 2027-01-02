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
printf 'xara stand-in\n' > "$src/bin/xara"
printf 'varanny stand-in\n' > "$src/bin/varanny"
printf 'tci-bridge stand-in\n' > "$src/bin/tci-bridge"
cp -R "$repo/deploy" "$src/deploy"
cp -R "$repo/web/link705web" "$src/web/link705web"
mkdir -p "$src/tci" && cp -R "$repo/tci/link705tci" "$src/tci/link705tci" && rm -rf "$src/tci/link705tci/__pycache__"
for s in install-card.sh install-qft8.sh bridge-env-update.sh watch-cat.sh; do cp "$repo/scripts/$s" "$src/scripts/$s"; done
cp "$repo/VERSION" "$src/VERSION"

# Fakes, each noting its name and arguments in $tmp/calls.
mkdir -p "$tmp/bin" "$tmp/lib"
fake() { printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\n%s\n' "$1" "$tmp" "${2:-exit 0}" > "$tmp/bin/$1"; }
# systemctl is-active answers from $tmp/active (inactive without it); the
# update's unit from $tmp/update-active (inactive without it).
# Units listed (one per line) in $tmp/units-absent do not exist: cat, disable,
# stop and restart of them fail (1, 1, 5, 5); stop fails for units listed in
# $tmp/stop-fails.
fake systemctl '[ "$1" = is-active ] && { case "$2" in link705-update*) cat '"$tmp"'/update-active 2>/dev/null || echo inactive ;; link705-varanny*) cat '"$tmp"'/varanny-active 2>/dev/null || echo inactive ;; link705-hamlib*) cat '"$tmp"'/hamlib-active 2>/dev/null || echo inactive ;; *) cat '"$tmp"'/active 2>/dev/null || echo inactive ;; esac; }
case "$1" in cat|disable|stop|restart) [ -e '"$tmp"'/units-absent ] && grep -q -x -F "$2" '"$tmp"'/units-absent && exit 5 ;; esac
[ "$1" = stop ] && [ -e '"$tmp"'/stop-fails ] && grep -q -x -F "$2" '"$tmp"'/stop-fails && exit 1
exit 0'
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
fake sync
fake systemd-run
fake chown
# rm and mv note every call and do it; rm fails for a path that holds the text
# in $tmp/rm-fails, when that file exists. rm keeps the first 4 KiB of every
# plain file it is given in $tmp/removed (the path with / and spaces as _):
# what the file held at its removal.
fake rm '[ -e '"$tmp"'/rm-fails ] && case "$*" in *"$(cat '"$tmp"'/rm-fails)"*) exit 1 ;; esac
mkdir -p '"$tmp"'/removed
for a; do [ -f "$a" ] && [ ! -L "$a" ] && head -c 4096 "$a" > '"$tmp"'/removed/"$(printf %s "$a" | tr "/ " "__")"; done
exec /bin/rm "$@"'
fake mv 'exec /bin/mv "$@"'
# dd notes its call (wipe_file's zeros where there is no shred) and does it.
fake dd 'exec /bin/dd "$@"'
# fstrim notes its call; it fails when $tmp/fstrim-fails exists, and hangs
# (until it is killed) when $tmp/fstrim-hangs does.
fake fstrim '[ -e '"$tmp"'/fstrim-fails ] && exit 1; [ -e '"$tmp"'/fstrim-hangs ] && exec sleep 30; exit 0'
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
[ -e "$tmp/ssh-fails" ] && { echo "ssh-login: the password of pi could not be removed" >&2; exit 1; }
echo "ssh-login: the card has new SSH host keys"
exit 0
EOT
# tailscale notes its call with whether the card was writable then, and fails
# (exit 1, the helper's words) when $tmp/ts-fails exists. The real one removes
# SSH's lock itself; the reset only calls it and reports.
cat > "$tmp/lib/tailscale" <<EOT
#!/bin/sh
echo "tailscale \$* card=\$(cat $tmp/opts)" >> "$tmp/calls"
[ -e "$tmp/ts-fails" ] && { echo "tailscale: reset: SSH's lock could not be removed" >&2; exit 1; }
exit 0
EOT
# tcibridge notes its call with whether the card was writable then, and then
# is the real helper (so the reset's file-by-file comparison with a fresh
# install covers what it removes); it fails (exit 1, the helper's words)
# without doing anything when $tmp/tb-fails exists.
cp "$repo/deploy/helpers/tcibridge.sh" "$tmp/lib/tcibridge-real"
cat > "$tmp/lib/tcibridge" <<EOT
#!/bin/sh
echo "tcibridge \$* card=\$(cat $tmp/opts)" >> "$tmp/calls"
[ -e "$tmp/tb-fails" ] && { echo "tcibridge: could not remove /opt/link705-tcibridge" >&2; exit 1; }
exec bash "$tmp/lib/tcibridge-real" "\$@"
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
# home of qft8 (made by the installer's useradd from /etc/skel), and a file
# beside every place the reset empties. cloud-init's files of the first boot
# are there too; the reset removes them (see first_boot_files).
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
  # qFT8's home as useradd --create-home makes it: the skeleton's files.
  mkdir -p "$root/etc/skel"; echo profile > "$root/etc/skel/.profile"; echo bashrc > "$root/etc/skel/.bashrc"
  cp "$root/etc/skel/.profile" "$root/etc/skel/.bashrc" "$root/var/lib/qft8/"
  echo k > "$root/opt/keep/f"; echo k > "$root/opt/qFT8-v3.39-linux-arm64"
  echo k > "$root/var/lib/link705/staging-manual/qFT8-v3.39-linux-arm64.tar.gz"; echo k > "$root/var/lib/link705/keep"
  echo k > "$root/etc/link705/keep.conf"; echo k > "$root/var/lib/alsa/other.state"
  # The image's own record of the base system (the update compares by it): kept.
  mkdir -p "$root/usr/local/share/link705"; echo base > "$root/usr/local/share/link705/base-os"
  # Imager's seed files that a reset keeps (the login user and SSH), and
  # cloud-init's own files beside the two that hold the network.
  mkdir -p "$root/boot/firmware" "$root/etc/cloud" "$root/var/lib/cloud/instances/i-0123/sem" "$root/var/lib/cloud/data" \
    "$root/var/lib/cloud/instances/i-0123/handlers/sub"
  echo "#cloud-config users: pi" > "$root/boot/firmware/user-data"; echo "instance-id: i-0123" > "$root/boot/firmware/meta-data"
  echo "arm_64bit=1" > "$root/boot/firmware/config.txt"; echo "users: pi" > "$root/var/lib/cloud/instances/i-0123/user-data.txt"
  echo done > "$root/var/lib/cloud/instances/i-0123/sem/config_users"; echo i-0123 > "$root/var/lib/cloud/data/instance-id"
  printf '[connection]\nid=y\n' > "$root/etc/NetworkManager/conf.d/link705-0123456789ab.nmconnection"
  # The card's identity: its machine id, and D-Bus's a link to it, as on
  # Raspberry Pi OS.
  mkdir -p "$root/var/lib/dbus"
  echo 0123456789abcdef0123456789abcdef > "$root/etc/machine-id"; chmod 444 "$root/etc/machine-id"
  ln -s /etc/machine-id "$root/var/lib/dbus/machine-id"
}
image
bash "$src/scripts/install-card.sh" --files-only --root "$root" > "$tmp/out" 2> "$tmp/err" || fail "setup: the installer failed: $(cat "$tmp/err")"
[ -f "$ap" ] && [ -f "$root/etc/link705/qft8-bridge.env" ] && [ -f "$root/etc/link705/config.json" ] || fail "setup: the installer made no settings"
listing "$root" > "$tmp/fresh"
cp -Rp "$root" "$tmp/fresh-root"
# but_id: a listing without the machine id, which a reset makes new, as a
# flash does (tested on its own below).
but_id() { grep -v -E '^\./etc/machine-id '; }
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
  # An update downloaded and staged, and its marker.
  mkdir -p "$root/var/lib/link705/staging-update/tree/deploy"
  echo u > "$root/var/lib/link705/staging-update/link705-update.tar.gz"; echo s > "$root/var/lib/link705/staging-update/SHA256SUMS"
  echo u > "$root/var/lib/link705/staging-update/tree/deploy/x"
  printf 'version=1.3\nsha256=ab\nmode=hat\ntag=v1.3\n' > "$root/var/lib/link705/update-pending"
  echo on > "$root/etc/link705/updates"
  echo off > "$root/etc/link705/update-betas"
  echo "QFT8_BRIDGE_PASSWORD=my-own-pass-1" > "$root/etc/link705/bridge-password.env"
  echo answered > "$root/etc/link705/radio-check"
  printf '{\n  "rig_model": 2057,\n  "baud_rate": 115200\n}\n' > "$root/etc/link705/radio.json"
  echo '{"rig_model": 2' > "$root/etc/link705/radio.json.AbCdEf"
  printf 'QFT8_TX_VOLUME=10\nQFT8_CAT_DEVICE=/dev/serial/by-id/usb-x\n' >> "$root/etc/link705/qft8-bridge.env"
  echo '{"cat_device": "/dev/serial/by-id/usb-x"}' > "$root/etc/link705/config.json"; chmod 600 "$root/etc/link705/config.json"
  printf 'TCI_RADIO=qmx\nCAT_DRIVER=hamlib\nCAT_DEVICE=/dev/serial/by-id/usb-QMX\n' >> "$root/etc/link705/tci.env"
  printf 'VARANNY_CALL=AC8L\nXARA_HF_BANDWIDTH=500\n' >> "$root/etc/link705/varanny.env"
  printf 'HAMLIB_PORT=4599\nHAMLIB_BIND=192.168.1.5\n' >> "$root/etc/link705/hamlib.env"
  echo 'HAMLIB_BIND=192.' > "$root/etc/link705/hamlib.env.AbCdEf"
  mkdir -p "$root/etc/link705/xara/keying-hf"; echo table > "$root/etc/link705/xara/keying-hf/own-table"; echo top > "$root/etc/link705/xara/note"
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
  # Half-written settings, left by a power cut in write_atomic or write_secret.
  echo "QFT8_BRIDGE_PASSWORD=my-own-pass-1" > "$root/etc/link705/bridge-password.env.Ab12Cd"
  # TCIBridge chosen, installed (a version and one half unpacked), its radio
  # saved with a half-written copy, a download in the staging, its status.
  mkdir -p "$root/etc/systemd/system/link705-tci.service.d" "$root/opt/link705-tcibridge/1.0.6-link705.1/hamlib/bin" \
    "$root/opt/link705-tcibridge/1.0.6-link705.2.new" "$root/var/lib/link705/staging-tcibridge"
  cp "$repo/deploy/link705-tci-tcibridge.conf" "$root/etc/systemd/system/link705-tci.service.d/tcibridge.conf"
  for v in tci-bridge hamlib/bin/rigctl hamlib/bin/rigctld; do echo p > "$root/opt/link705-tcibridge/1.0.6-link705.1/$v"; chmod 0755 "$root/opt/link705-tcibridge/1.0.6-link705.1/$v"; done
  ln -s 1.0.6-link705.1 "$root/opt/link705-tcibridge/current"
  echo half > "$root/opt/link705-tcibridge/1.0.6-link705.2.new/tci-bridge"
  printf '{\n  "rig_model": 2060,\n  "serial_port": "/run/link705-tci/ports/Digirig_Zero-Radio_B"\n}\n' > "$root/etc/link705/tcibridge.json"
  echo '{"rig_model": 2' > "$root/etc/link705/tcibridge.json.Tb12Cd"
  echo part > "$root/var/lib/link705/staging-tcibridge/link705-tcibridge-1.0.6-link705.1-arm64.tar.gz"
  echo "QFT8_TX_VOLUME=10" > "$root/etc/link705/qft8-bridge.env.Xy34Zz"; echo '{"x": 1}' > "$root/etc/link705/config.json.Qq11Ww"
  for n in sound-saved wifi-mode tailscale radio-check tci.env; do echo "left $n" > "$root/etc/link705/$n.Lf01Ov"; done
  # Passwords in the saved networks, and a ~ copy and a leftover of one.
  printf 'psk=correct horse\n' >> "$conns/link705-0123456789ab.nmconnection"
  cp "$conns/link705-0123456789ab.nmconnection" "$conns/link705-0123456789ab.nmconnection~"
  cp "$conns/link705-0123456789ab.nmconnection" "$conns/link705-0123456789ab.nmconnection.Tm01Pq"
  # More of qFT8's own directory (any depth) and of its home.
  mkdir -p "$root/var/lib/qft8/.qft8-bridge/keys/old"; echo NEWPASS0 > "$root/var/lib/qft8/.qft8-bridge/keys/old/password"
  echo k > "$root/var/lib/qft8/.cache-x"; mkdir -p "$root/var/lib/qft8/.java/prefs"; echo p > "$root/var/lib/qft8/.java/prefs/x"
  # cloud-init's other files of the first boot, two directories down too.
  echo "#cloud-config password: correct horse" > "$root/var/lib/cloud/instances/i-0123/cloud-config.txt"
  echo 'deep correct horse' > "$root/var/lib/cloud/instances/i-0123/handlers/sub/deep.txt"
  echo '{"correct horse": 1}' > "$root/var/lib/cloud/data/result.json"
  # A second name, outside the card, for every single file that holds a
  # secret: what becomes of the file's blocks shows there. Not for the files
  # of a walk through a directory (qFT8's own, cloud-init's): a second name
  # is what keeps such a file from being overwritten; what they held at
  # their removal shows in $tmp/removed.
  /bin/rm -rf "$tmp/links"; mkdir -p "$tmp/links"
  secret_files | while IFS= read -r f; do ln "$root/$f" "$tmp/links/$(printf '%s' "$f" | tr '/ ' '__')"; done
}
# secret_files: the single files of dirty() that hold or held a secret.
secret_files() {
  printf '%s\n' etc/link705/bridge-password.env etc/link705/bridge-password.env.Ab12Cd \
    etc/NetworkManager/system-connections/link705-0123456789ab.nmconnection \
    "etc/NetworkManager/system-connections/link705-0123456789ab.nmconnection~" \
    etc/NetworkManager/system-connections/link705-0123456789ab.nmconnection.Tm01Pq \
    etc/NetworkManager/system-connections/preconfigured.nmconnection "etc/NetworkManager/system-connections/Home WiFi.nmconnection" \
    etc/netplan/50-cloud-init.yaml "etc/netplan/$wifi_np" boot/firmware/network-config
}
# walked_files: the files of dirty() in the directories walked through.
walked_files() {
  printf '%s\n' var/lib/qft8/.qft8-bridge/password var/lib/qft8/.qft8-bridge/access var/lib/qft8/.qft8-bridge/keys/old/password \
    var/lib/cloud/instances/i-0123/network-config.json var/lib/cloud/instances/i-0123/obj.pkl \
    var/lib/cloud/instances/i-0123/cloud-config.txt var/lib/cloud/instances/i-0123/user-data.txt \
    var/lib/cloud/instances/i-0123/handlers/sub/deep.txt var/lib/cloud/data/result.json
}
# removed_as <path under the root>: what rm was given for it.
removed_as() { printf '%s' "$tmp/removed/$(printf '%s' "$root/$1" | tr '/ ' '__')"; }
# links_wiped <what>: every second name made by dirty() is zeros over its
# whole length: the file was overwritten in place before it was removed; and
# every file of a walk was zeros when rm was given it.
links_wiped() {
  local f
  for f in "$tmp/links"/*; do
    [ -s "$f" ] && [ "$(tr -d '\000' < "$f" | wc -c | tr -d ' ')" = 0 ] || fail "$1: ${f##*/} was not overwritten before it was removed: $(head -c 60 "$f")"
  done
  walked_files | while IFS= read -r f; do
    [ -s "$(removed_as "$f")" ] && [ "$(tr -d '\000' < "$(removed_as "$f")" | wc -c | tr -d ' ')" = 0 ] || fail "$1: $f was not overwritten before it was removed"
  done || exit 1
}
# first_boot_files: a listing without cloud-init's plain files of the first
# boot (every file under /var/lib/cloud/instances/<id>/ and /var/lib/cloud/data/),
# which the reset removes; their directories stay.
first_boot_files() { grep -v -E '^\./var/lib/cloud/(instances/[^/]+|data)/.* [0-7]+ [0-9a-f]{64}$'; }
reset_run() {
  /bin/rm -rf "$tmp/run" "$tmp/fetch-busy" "$tmp/radio-busy" "$tmp/ro-fails" "$tmp/setmode-fails" "$tmp/setmode-keeps-bridge" \
    "$tmp/boot-opts" "$tmp/boot-rw-fails" "$tmp/rm-fails" "$tmp/radio-busy-later" "$tmp/radio-n" "$tmp/stray" "$tmp/stray-survives-term" "$tmp/stray-survives-kill" \
    "$tmp/update-active" "$tmp/varanny-active" "$tmp/hamlib-active" "$tmp/under-fails" "$tmp/ssh-owner" "$tmp/ssh-fails" "$tmp/ts-fails" "$tmp/tb-fails" "$tmp/units-absent" "$tmp/stop-fails" "$tmp/fstrim-fails" "$tmp/fstrim-hangs" "$tmp/removed"
  : > "$tmp/calls"; echo ro > "$tmp/opts"; echo active > "$tmp/active"
}
# update_run_files: what an update leaves in the run directory (made after reset_run, which empties it).
update_run_files() {
  mkdir -p "$tmp/run"
  for n in update-latest update-notes update.status update.size update-install.err; do echo "left $n" > "$tmp/run/$n"; done
  : > "$tmp/run/update.lock"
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

fresh_card; dirty; reset_run; update_run_files
run RESET
[ "$rc" -eq 0 ] || fail "reset: exit $rc: $(cat "$tmp/err")"
for n in update-latest update-notes update.status update.size update-install.err; do [ ! -e "$tmp/run/$n" ] || fail "reset: $n is left in the run directory"; done
[ -e "$tmp/run/update.lock" ] || fail "reset: the update's lock file was removed"
[ ! -e "$root/var/lib/link705/update-pending" ] || fail "reset: the update marker is left"
[ ! -e "$root/etc/link705/updates" ] || fail "reset: the Updates switch is left on"
[ ! -e "$root/etc/link705/update-betas" ] || fail "reset: the Betas switch is left"
[ -d "$root/var/lib/link705/staging-update" ] && [ -z "$(ls -A "$root/var/lib/link705/staging-update")" ] || fail "reset: staging-update is not an empty directory"
[ "$(cat "$root/usr/local/share/link705/base-os")" = base ] || fail "reset: base-os was not kept"
ok "an update's leftovers are gone (its staging emptied but the directory kept, the marker, the run files; the lock file stays), the Updates switch is off again, and base-os is kept"
[ ! -s "$tmp/err" ] || fail "reset: said on stderr: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/out")" = "factory-reset: done; the card restarts as Link-705" ] || fail "reset: last line: $(tail -n 1 "$tmp/out")"
grep -q -x 'factory-reset: qFT8 removed' "$tmp/out" || fail "reset: no line for qFT8: $(cat "$tmp/out")"
[ "$(grep -c '^factory-reset: ' "$tmp/out")" -ge 7 ] || fail "reset: not one line per step: $(cat "$tmp/out")"
# The staging of an older release's download is emptied, not removed (the
# installer removes the folder): checked below, so left out of the comparison.
listing "$root" | but_id | grep -v '^\./var/lib/link705/staging-tcibridge ' > "$tmp/after"
# What the reset leaves that a fresh install does not have: the two
# directories qFT8 made, emptied (their owner is qFT8's, kept as it was).
but_id < "$tmp/fresh" > "$tmp/fresh-but-id"
first_boot_files < "$tmp/fresh-but-id" > "$tmp/fresh-reset"
extra=$(LC_ALL=C comm -13 "$tmp/fresh-reset" "$tmp/after" | sed 's/ [0-7]*$//' | tr '\n' '|')
missing=$(LC_ALL=C comm -23 "$tmp/fresh-reset" "$tmp/after" | tr '\n' '|')
[ -z "$missing" ] || fail "reset: different from a fresh install, or missing: $missing (has: $(LC_ALL=C comm -13 "$tmp/fresh-reset" "$tmp/after" | tr '\n' '|'))"
[ -z "$extra" ] || fail "reset: more than a fresh install has: $extra"
ok "a used card after the reset is, file by file (contents, modes, links), the card a fresh install makes on the same system, but for the new machine id and cloud-init's files of the first boot (their directories kept); qFT8's home is the skeleton's files again and /opt/qft8 is gone; the wired netplan file, the keys, and everything beside the places emptied are kept"

links_wiped reset
for n in qft8-bridge.env config.json bridge-password.env sound-saved wifi-mode tailscale radio-check tci.env varanny.env hamlib.env radio.json; do
  ls "$root/etc/link705" | grep -q -E "^$(printf '%s' "$n" | sed 's/\./\\./g')\.[A-Za-z0-9]{6}\$" && fail "reset: a leftover of $n is left: $(ls "$root/etc/link705")"
done
ok "every file that held a secret (the bridge passwords and their leftover, every file of qFT8's own directory at any depth, the saved networks with their ~ copy and leftover, the netplan files with wifis:, Imager's seed, every file of cloud-init's first boot) was overwritten in place before it was removed: a second name made beforehand holds only zeros"

cmp -s "$root/etc/link705/qft8-bridge.env" "$repo/deploy/qft8-bridge.env.example" || fail "reset: the settings are not the shipped example"
cmp -s "$root/etc/link705/config.json" "$repo/deploy/config.example.json" || fail "reset: config.json is not the shipped example"
for f in radio.json radio.json.AbCdEf; do [ ! -e "$root/etc/link705/$f" ] || fail "reset: the saved radio is left: $f"; done
[ -e "$root/var/lib/link705/keep" ] || fail "reset: the other files of /var/lib/link705 were not kept"
cmp -s "$root/etc/link705/tci.env" "$repo/deploy/tci.env.example" || fail "reset: the TCI settings are not the shipped example"
cmp -s "$root/etc/link705/varanny.env" "$repo/deploy/varanny.env.example" || fail "reset: the Varanny settings are not the shipped example"
grep -q AC8L "$root/etc/link705/varanny.env" && fail "reset: the callsign is left in varanny.env"
[ "$(mode "$root/etc/link705/varanny.env")" = 644 ] || fail "reset: varanny.env mode $(mode "$root/etc/link705/varanny.env")"
grep -q -E "^chown root:root $root/etc/link705/varanny\.env\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: varanny.env was not given to root:root: $(grep '^chown' "$tmp/calls")"
cmp -s "$root/etc/link705/hamlib.env" "$repo/deploy/hamlib.env.example" || fail "reset: Hamlib Streaming's settings are not the shipped example"
[ "$(mode "$root/etc/link705/hamlib.env")" = 644 ] || fail "reset: hamlib.env mode $(mode "$root/etc/link705/hamlib.env")"
grep -q -E "^chown root:root $root/etc/link705/hamlib\.env\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: hamlib.env was not given to root:root: $(grep '^chown' "$tmp/calls")"
[ -e "$root/etc/link705/xara" ] && fail "reset: /etc/link705/xara is left: $(ls -R "$root/etc/link705/xara")"
[ "$(mode "$root/etc/link705/tci.env")" = 644 ] || fail "reset: tci.env mode $(mode "$root/etc/link705/tci.env")"
grep -q -E "^chown root:root $root/etc/link705/tci\.env\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: tci.env was not given to root:root: $(grep '^chown' "$tmp/calls")"
[ "$(mode "$root/etc/link705/qft8-bridge.env")" = 644 ] && [ "$(mode "$root/etc/link705/config.json")" = 640 ] || fail "reset: settings modes $(mode "$root/etc/link705/qft8-bridge.env") $(mode "$root/etc/link705/config.json")"
grep -q -E "^chown root:root $root/etc/link705/qft8-bridge\.env\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: the settings were not given to root:root: $(grep '^chown' "$tmp/calls")"
grep -q -E "^chown root:link705 $root/etc/link705/config\.json\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: config.json was not given to root:link705: $(grep '^chown' "$tmp/calls")"
grep -q -E "^chown root:root $root/etc/link705/sound-saved\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: sound-saved was not given to root:root: $(grep '^chown' "$tmp/calls")"
grep -q -E "^chown root:root $root/etc/machine-id\.[A-Za-z0-9]+\$" "$tmp/calls" || fail "reset: the machine id was not given to root:root: $(grep '^chown' "$tmp/calls")"
[ "$(grep -c '^chown ' "$tmp/calls")" = 7 ] || fail "reset: other chowns: $(grep '^chown' "$tmp/calls")"
grep -q -x 'ssid=76;105;110;107;45;55;48;53;' "$ap" && grep -q -x 'psk=abcdefgh' "$ap" || fail "reset: the card's own network is not Link-705 with abcdefgh: $(cat "$ap")"
[ "$(cat "$netplan/$wired")" = "$(cat "$tmp/fresh-root/etc/netplan/$wired")" ] || fail "reset: the wired network changed"
outside_kept reset
for f in boot/firmware/network-config var/lib/cloud/instances/i-0123/network-config.json var/lib/cloud/instances/i-0123/obj.pkl \
  etc/NetworkManager/system-connections/preconfigured.nmconnection "etc/NetworkManager/system-connections/Home WiFi.nmconnection" \
  etc/netplan/50-cloud-init.yaml etc/link705/bridge-password.env.Ab12Cd etc/link705/qft8-bridge.env.Xy34Zz etc/link705/config.json.Qq11Ww; do
  [ ! -e "$root/$f" ] || fail "reset: $f is left"
done
for f in boot/firmware/user-data boot/firmware/meta-data etc/cloud/cloud-init.disabled etc/netplan/60-wired.yaml; do
  cmp -s "$root/$f" "$tmp/fresh-root/$f" || fail "reset: $f changed or is gone"
done
for f in var/lib/cloud/instances/i-0123/user-data.txt var/lib/cloud/instances/i-0123/cloud-config.txt var/lib/cloud/instances/i-0123/sem/config_users \
  var/lib/cloud/instances/i-0123/handlers/sub/deep.txt var/lib/cloud/data/instance-id var/lib/cloud/data/result.json; do
  [ ! -e "$root/$f" ] || fail "reset: cloud-init's $f is left"
done
for d in var/lib/cloud/instances/i-0123 var/lib/cloud/instances/i-0123/sem var/lib/cloud/instances/i-0123/handlers/sub var/lib/cloud/data; do
  [ -d "$root/$d" ] && [ ! -L "$root/$d" ] || fail "reset: cloud-init's directory $d is gone"
done
grep -r -l -F 'correct horse' "$root" && fail "reset: the Wi-Fi password is still on the card"
grep -q -x 'factory-reset: netplan file removed: 50-cloud-init.yaml' "$tmp/out" || fail "reset: the netplan file is not named: $(cat "$tmp/out")"
grep -q -x "factory-reset: netplan file removed: $wifi_np" "$tmp/out" || fail "reset: the Imager netplan file is not named"
grep -q -x 'factory-reset: 9 files of saved networks removed' "$tmp/out" || fail "reset: the count of network files: $(cat "$tmp/out")"
grep -q -i 'home' "$tmp/out" "$tmp/err" && fail "reset: a network's name was printed"
grep -q -E '^(mount|findmnt) .*/boot' "$tmp/calls" && fail "reset: the boot partition was remounted under a made-up root: $(calls)"
ok "Imager's seed file, every file of cloud-init's first boot (two directories down too; the directories kept), every file in NetworkManager's directory but the own one (whatever its name), every netplan file with wifis: and half-written settings are gone; user-data, meta-data and cloud-init.disabled are kept; no copy of the password is left anywhere; netplan names and the count of network files are said, never a network's name"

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
last_rm=$(grep -n -E '^rm ' "$tmp/calls" | grep -v -F "$ap." | tail -1 | cut -d: -f1)
[ -n "$ap_written" ] && [ "$ap_written" -gt "$last_rm" ] || fail "order: the card's own network was not written after the removals: $(calls)"
[ "$(line_of '^mount -o remount,ro')" -gt "$ap_written" ] || fail "order: the card closed before the Wi-Fi step: $(calls)"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "order: the restart is not the last call: $(calls)"
[ "$(line_of '^systemd-run')" -gt "$(line_of '^mount -o remount,ro')" ] || fail "order: restarted before the card was closed"
[ "$(cat "$tmp/opts")" = ro ] || fail "reset: card left writable"
grep -v -E '^systemctl (cat|disable|stop) (link705-gpsd|link705-gps-i2c@[13])$|^systemctl (cat|restart) chrony$' "$tmp/calls" | grep -q -E '^(nmcli|systemctl (reload|restart|stop|start|disable|enable))' && fail "reset: a network reload or a unit change of its own: $(calls)"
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

# Tailscale: signed out, removed, and SSH freed from it, a step of its own
# with the card open, before the SSH login step (so that a card from the image
# is switched off and locked after its Tailscale lock is gone).
[ "$(grep -c '^tailscale' "$tmp/calls")" -eq 1 ] || fail "tailscale: not called once: $(calls)"
grep -q -x 'tailscale reset card=rw' "$tmp/calls" || fail "tailscale: not 'reset' with the card open: $(grep '^tailscale' "$tmp/calls")"
[ "$(line_of '^tailscale')" -gt "$(line_of '^under-clean')" ] || fail "tailscale: before under-clean: $(calls)"
[ "$(line_of '^tailscale')" -lt "$(line_of '^ssh-login')" ] || fail "tailscale: not before ssh-login: $(calls)"
grep -q -x "factory-reset: Tailscale switched off, signed out and removed; SSH is no longer tied to it" "$tmp/out" || fail "tailscale: no line for the step: $(cat "$tmp/out")"
ok "Tailscale: tailscale reset once, with the card open, before ssh-login reset; the step's line said"

# TCIBridge (beta): the choice goes, and with it an older release's saved radio
# and download; the program that came with the card stays. A step of its own with the card open, after standby (the TCI unit is
# stopped) and before the SSH login step. The comparison with a fresh install
# above has already found none of its files.
[ "$(grep -c '^tcibridge' "$tmp/calls")" -eq 1 ] || fail "tcibridge: not called once: $(calls)"
grep -q -x 'tcibridge reset card=rw' "$tmp/calls" || fail "tcibridge: not 'reset' with the card open: $(grep '^tcibridge' "$tmp/calls")"
[ "$(line_of '^tcibridge')" -gt "$(line_of '^set-mode standby')" ] || fail "tcibridge: before standby: $(calls)"
[ "$(line_of '^tcibridge')" -lt "$(line_of '^ssh-login')" ] || fail "tcibridge: not before ssh-login: $(calls)"
grep -q -x "factory-reset: the TCI server is the card's own again" "$tmp/out" || fail "tcibridge: no line for the step: $(cat "$tmp/out")"
for f in etc/systemd/system/link705-tci.service.d opt/link705-tcibridge etc/link705/tcibridge.json etc/link705/tcibridge.json.Tb12Cd \
  var/lib/link705/staging-tcibridge/link705-tcibridge-1.0.6-link705.1-arm64.tar.gz; do
  [ ! -e "$root/$f" ] && [ ! -L "$root/$f" ] || fail "tcibridge: $f is left"
done
[ -d "$root/var/lib/link705/staging-tcibridge" ] || fail "tcibridge: the staging folder itself is gone"
[ -x "$root/usr/local/bin/tci-bridge" ] && cmp -s "$root/usr/local/bin/tci-bridge" "$src/bin/tci-bridge" || fail "tcibridge: the card's program is gone or changed"
grep -q -x 'systemctl daemon-reload' "$tmp/calls" || fail "tcibridge: systemd was not told that the drop-in went: $(calls)"
ok "TCIBridge: tcibridge reset once, with the card open, after standby and before ssh-login reset; the drop-in and its folder, an older release's program, saved radio (with its half-written copy) and download are gone, the card's program and the staging folder stay; the step's line said"

# The SSH login of a card made from the image: off again, a step of its own
# with the card open, before the Wi-Fi step.
[ "$(grep -c '^ssh-login' "$tmp/calls")" -eq 1 ] || fail "ssh-login: not called once: $(calls)"
grep -q -x 'ssh-login reset card=rw' "$tmp/calls" || fail "ssh-login: not 'reset' with the card open: $(grep '^ssh-login' "$tmp/calls")"
[ "$(line_of '^ssh-login')" -gt "$(line_of '^under-clean')" ] || fail "ssh-login: before under-clean: $(calls)"
[ "$(line_of '^ssh-login')" -lt "$first_wifi" ] || fail "ssh-login: not before the Wi-Fi step: $(calls)"
grep -q -x "factory-reset: the SSH login is as the image ships it: SSH off, no password, no keys, none of its own files; a new password can be generated" "$tmp/out" || fail "ssh-login: no line for the step: $(cat "$tmp/out")"
grep -q -x "ssh-login: the card has new SSH host keys" "$tmp/out" || fail "ssh-login: its words are not shown: $(cat "$tmp/out")"
ok "a card made from the image: its SSH login as the image ships it (ssh-login reset), once, with the card open, before Wi-Fi; its words and the step's line said"

# The card's identity: a new machine id after the SSH login step, before Wi-Fi.
grep -q -x '0123456789abcdef0123456789abcdef' "$tmp/fresh-root/etc/machine-id" || fail "setup: the fresh card has no machine id"
id_now=$(cat "$root/etc/machine-id")
printf '%s\n' "$id_now" | grep -q -x -E '[0-9a-f]{32}' || fail "machine id: not 32 lowercase hex characters: $id_now"
[ "$id_now" != 0123456789abcdef0123456789abcdef ] || fail "machine id: not new"
[ "$(wc -l < "$root/etc/machine-id" | tr -d ' ')" = 1 ] && [ "$(wc -c < "$root/etc/machine-id" | tr -d ' ')" = 33 ] || fail "machine id: not one line of 32 characters"
[ "$(mode "$root/etc/machine-id")" = 444 ] || fail "machine id: mode $(mode "$root/etc/machine-id")"
[ -L "$root/var/lib/dbus/machine-id" ] && [ "$(readlink "$root/var/lib/dbus/machine-id")" = /etc/machine-id ] || fail "machine id: D-Bus's link was not left as it is"
mid_line=$(line_of "^mv .*/etc/machine-id\\.[A-Za-z0-9]+ $root/etc/machine-id\$")
[ -n "$mid_line" ] && [ "$mid_line" -gt "$(line_of '^ssh-login')" ] && [ "$mid_line" -lt "$first_wifi" ] || fail "machine id: not written (whole, by a rename) after ssh-login and before Wi-Fi: $(calls)"
grep -q -x "factory-reset: the card has a new identity (SSH host keys, machine id)" "$tmp/out" || fail "machine id: no line: $(cat "$tmp/out")"
ok "a card made from the image gets a new machine id (32 lowercase hex characters, 0444, root:root, written whole by a rename) after its SSH login step and before Wi-Fi; D-Bus's link to it is left; said in one line"

# D-Bus's own copy, when it is a plain file, gets the same id.
fresh_card; dirty; reset_run; rm -f "$root/var/lib/dbus/machine-id"; cp "$root/etc/machine-id" "$root/var/lib/dbus/machine-id"
run RESET
[ "$rc" -eq 0 ] || fail "dbus copy: exit $rc: $(cat "$tmp/err")"
[ ! -L "$root/var/lib/dbus/machine-id" ] && cmp -s "$root/var/lib/dbus/machine-id" "$root/etc/machine-id" || fail "dbus copy: not the same id"
[ "$(cat "$root/etc/machine-id")" != 0123456789abcdef0123456789abcdef ] || fail "dbus copy: the id is not new"
[ "$(mode "$root/var/lib/dbus/machine-id")" = 444 ] || fail "dbus copy: mode $(mode "$root/var/lib/dbus/machine-id")"
# A machine id that is a symbolic link: left, said, counted.
fresh_card; dirty; reset_run; rm -f "$root/etc/machine-id"; echo 'outside id' > "$tmp/outside-id"; ln -s "$tmp/outside-id" "$root/etc/machine-id"
run RESET
[ "$rc" -eq 1 ] || fail "machine id a link: exit $rc"
[ -L "$root/etc/machine-id" ] && [ "$(cat "$tmp/outside-id")" = 'outside id' ] || fail "machine id a link: replaced or its target written"
grep -q -F "factory-reset: $root/etc/machine-id is a symbolic link; it was not followed and was left as it is" "$tmp/err" || fail "machine id a link: not said: $(cat "$tmp/err")"
grep -q -x "factory-reset: failed: the card's machine id was not renewed" "$tmp/err" || fail "machine id a link: not counted: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "machine id a link: last line: $(tail -n 1 "$tmp/err")"
rm -f "$tmp/outside-id"
ok "a plain-file D-Bus machine id gets the same new id (0444); a /etc/machine-id that is a symbolic link is left (its target untouched), said and counted"

fresh_card; dirty; reset_run; : > "$tmp/ssh-owner"
run RESET
[ "$rc" -eq 0 ] || fail "owner's login: exit $rc: $(cat "$tmp/err")"
grep -q -x "factory-reset: the SSH login is the owner's (the card was not made from the image): left as it is" "$tmp/out" || fail "owner's login: not said: $(cat "$tmp/out")"
[ ! -s "$tmp/err" ] || fail "owner's login: something on standard error: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/out")" = "factory-reset: done; the card restarts as Link-705" ] || fail "owner's login: last line: $(tail -n 1 "$tmp/out")"
cmp -s "$root/etc/machine-id" "$tmp/fresh-root/etc/machine-id" || fail "owner's login: the machine id changed"
grep -q 'new identity' "$tmp/out" && fail "owner's login: a new identity was said"
grep -q -E '^(mv|chown) .*machine-id' "$tmp/calls" && fail "owner's login: the machine id was written: $(calls)"
ok "a card set up with the installer (ssh-login refuses, exit 2): the owner's SSH is left as it is, said, no failure, nothing on standard error; its machine id is byte for byte as before"

fresh_card; dirty; reset_run; : > "$tmp/ts-fails"
run RESET
[ "$rc" -eq 1 ] || fail "tailscale fails: exit $rc"
grep -q -x "tailscale: reset: SSH's lock could not be removed" "$tmp/err" || fail "tailscale fails: the helper's words are not shown: $(cat "$tmp/err")"
grep -q -x "factory-reset: failed: Tailscale was not removed completely" "$tmp/err" || fail "tailscale fails: not said: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "tailscale fails: last line: $(tail -n 1 "$tmp/err")"
[ "$(line_of '^ssh-login')" -gt "$(line_of '^tailscale')" ] || fail "tailscale fails: ssh-login did not follow: $(calls)"
[ ! -e "$conns/preconfigured.nmconnection" ] && grep -q -x 'psk=abcdefgh' "$ap" || fail "tailscale fails: the Wi-Fi step was not done"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "tailscale fails: no restart: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "tailscale fails: card left writable"
ok "tailscale reset that fails: counted, its words and the step's said, the SSH and Wi-Fi steps still done, the card closed and restarted"

fresh_card; dirty; reset_run; : > "$tmp/tb-fails"
run RESET
[ "$rc" -eq 1 ] || fail "tcibridge fails: exit $rc"
grep -q -x "tcibridge: could not remove /opt/link705-tcibridge" "$tmp/err" || fail "tcibridge fails: the helper's words are not shown: $(cat "$tmp/err")"
grep -q -x "factory-reset: failed: the choice of TCI server was not put back completely" "$tmp/err" || fail "tcibridge fails: not said: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "tcibridge fails: last line: $(tail -n 1 "$tmp/err")"
[ "$(line_of '^ssh-login')" -gt "$(line_of '^tcibridge')" ] || fail "tcibridge fails: ssh-login did not follow: $(calls)"
[ ! -e "$conns/preconfigured.nmconnection" ] && grep -q -x 'psk=abcdefgh' "$ap" || fail "tcibridge fails: the Wi-Fi step was not done"
[ "$(cat "$tmp/opts")" = ro ] || fail "tcibridge fails: card left writable"
ok "tcibridge reset that fails: counted, its words and the step's said, the SSH and Wi-Fi steps still done, the card closed and restarted"

# GPS and the time server: both switches on, all their files there and their
# units enabled; after the reset none of it is, as on a fresh install. The
# image's own files (chrony's configuration, /etc/default/gpsd, which the
# installer made) are not touched.
gps_paths="etc/link705/gps etc/link705/timeserver etc/link705/gps.env etc/avahi/services/link705-gpsd.service etc/avahi/services/link705-ntp.service etc/NetworkManager/dnsmasq-shared.d/link705-ntp.conf"
fresh_card; dirty; reset_run
mkdir -p "$root/etc/avahi/services" "$root/etc/NetworkManager/dnsmasq-shared.d" "$root/etc/chrony"
printf 'on\n' > "$root/etc/link705/gps"; printf 'on\n' > "$root/etc/link705/timeserver"; printf 'GPS_PORT=/dev/serial0\n' > "$root/etc/link705/gps.env"
for f in etc/avahi/services/link705-gpsd.service etc/avahi/services/link705-ntp.service etc/NetworkManager/dnsmasq-shared.d/link705-ntp.conf; do echo gps > "$root/$f"; done
# The TCI server's announcement in the same directory, as if set-mode's
# standby (a fake here) had not taken it away.
cp "$repo/deploy/avahi-tci.service" "$root/etc/avahi/services/link705-tci.service"
echo "an earlier release wrote this" > "$root/etc/avahi/services/link705-hamlib.service"
echo 'pool 2.debian.pool.ntp.org iburst' > "$root/etc/chrony/chrony.conf"
cp "$root/etc/chrony/chrony.conf" "$tmp/chrony.conf.before"; cp "$root/etc/default/gpsd" "$tmp/gpsd.default.before"
run RESET
[ "$rc" -eq 0 ] || fail "gps: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "gps: said on stderr: $(cat "$tmp/err")"
for f in $gps_paths; do [ ! -e "$root/$f" ] && [ ! -L "$root/$f" ] || fail "gps: $f is left"; done
[ ! -e "$root/etc/avahi/services/link705-tci.service" ] || fail "reset: the TCI server's announcement (link705-tci.service) is left"
[ ! -e "$root/etc/avahi/services/link705-hamlib.service" ] || fail "reset: Hamlib Streaming's announcement (link705-hamlib.service) is left"
cmp -s "$root/etc/chrony/chrony.conf" "$tmp/chrony.conf.before" || fail "gps: chrony.conf changed or is gone"
cmp -s "$root/etc/default/gpsd" "$tmp/gpsd.default.before" || fail "gps: /etc/default/gpsd changed or is gone"
cmp -s "$root/etc/default/gpsd" "$tmp/fresh-root/etc/default/gpsd" || fail "gps: /etc/default/gpsd is not the image's"
[ -d "$root/etc/avahi/services" ] && [ -d "$root/etc/NetworkManager/dnsmasq-shared.d" ] || fail "gps: a directory of the image's is gone"
for u in link705-gpsd link705-gps-i2c@3 link705-gps-i2c@1; do
  grep -q -E "^systemctl disable .*$u( |\$)" "$tmp/calls" || fail "gps: $u was not disabled: $(calls)"
  grep -q -E "^systemctl stop .*$u( |\$)" "$tmp/calls" || fail "gps: $u was not stopped: $(calls)"
done
grep -q -x 'systemctl restart chrony' "$tmp/calls" || fail "gps: chrony was not restarted: $(calls)"
grep -q -E '^systemctl (mask|unmask|disable|stop|enable|restart) .*(gpsd\.(service|socket)|gpsdctl)' "$tmp/calls" && fail "gps: Debian's gpsd units were touched: $(calls)"
[ "$(grep -c '^systemctl restart chrony' "$tmp/calls")" = 1 ] || fail "gps: chrony: more than the one restart: $(calls)"
[ "$(line_of '^systemctl disable')" -gt "$(line_of '^tailscale')" ] || fail "gps: the step is not after Tailscale: $(calls)"
[ "$(line_of '^systemctl disable')" -lt "$(line_of '^ssh-login')" ] || fail "gps: the step is not before the SSH login: $(calls)"
grep -q -x 'factory-reset: GPS and the time server switched off, their files removed' "$tmp/out" || fail "gps: not said: $(cat "$tmp/out")"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "gps: no restart: $(calls)"
ok "GPS and the time server on: after the reset the switches, gps.env and the Avahi and dnsmasq files are gone, link705-gpsd and both I2C feeders disabled and stopped, chrony restarted; chrony.conf, /etc/default/gpsd and Debian's gpsd units untouched"

fresh_card; dirty; reset_run
mkdir -p "$root/etc/avahi/services"; printf 'on\n' > "$root/etc/link705/gps"; echo gps > "$root/etc/avahi/services/link705-gpsd.service"
printf 'on\n' > "$root/etc/link705/timeserver"; echo "etc/link705/timeserver" > "$tmp/rm-fails"
run RESET
[ "$rc" -eq 1 ] || fail "gps fails: exit $rc"
grep -q -x 'factory-reset: failed: GPS and the time server were not switched off completely' "$tmp/err" || fail "gps fails: not said: $(cat "$tmp/err")"
[ ! -e "$root/etc/link705/gps" ] && [ ! -e "$root/etc/avahi/services/link705-gpsd.service" ] || fail "gps fails: the other files were not removed"
[ -e "$root/etc/link705/timeserver" ] || fail "gps fails: setup"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "gps fails: no restart: $(calls)"
ok "a GPS file that cannot be removed: counted, the rest done, the card restarted"
/bin/rm -f "$tmp/rm-fails"
/bin/rm -f "$root/etc/link705/timeserver"

# A card without the GPS units and without chrony: nothing to do, no failure.
fresh_card; dirty; reset_run
printf '%s\n' link705-gpsd link705-gps-i2c@3 link705-gps-i2c@1 chrony > "$tmp/units-absent"
run RESET
[ "$rc" -eq 0 ] || fail "gps units absent: exit $rc: $(cat "$tmp/err")"
[ ! -s "$tmp/err" ] || fail "gps units absent: said on stderr: $(cat "$tmp/err")"
grep -q -E '^systemctl (disable|stop|restart) ' "$tmp/calls" && fail "gps units absent: a unit that is not there was changed: $(calls)"
ok "GPS units and chrony not installed: nothing to do, no step fails, exit 0"

# An installed unit whose stop fails is a failure; the others are still done.
fresh_card; dirty; reset_run
echo link705-gps-i2c@3 > "$tmp/stop-fails"
run RESET
[ "$rc" -eq 1 ] || fail "gps stop fails: exit $rc"
grep -q -x 'factory-reset: link705-gps-i2c@3 could not be stopped' "$tmp/err" || fail "gps stop fails: not said: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "gps stop fails: last line: $(tail -n 1 "$tmp/err")"
grep -q -x 'systemctl stop link705-gps-i2c@1' "$tmp/calls" && grep -q -x 'systemctl restart chrony' "$tmp/calls" || fail "gps stop fails: the rest was not done: $(calls)"
ok "an installed GPS unit that cannot be stopped: counted (1 step), the other units and chrony still done"

fresh_card; dirty; reset_run; : > "$tmp/ssh-fails"
run RESET
[ "$rc" -eq 1 ] || fail "ssh-login fails: exit $rc"
grep -q -x 'ssh-login: the password of pi could not be removed' "$tmp/err" || fail "ssh-login fails: the helper's words are not shown: $(cat "$tmp/err")"
grep -q -x "factory-reset: failed: the SSH login was not all put back as the image ships it" "$tmp/err" || fail "ssh-login fails: not said: $(cat "$tmp/err")"
[ "$(cat "$root/etc/machine-id")" != 0123456789abcdef0123456789abcdef ] || fail "ssh-login fails: the machine id was not renewed all the same"
grep -q -x "factory-reset: the card has a new machine id" "$tmp/out" || fail "ssh-login fails: the machine id's line: $(cat "$tmp/out")"
grep -q 'new identity' "$tmp/out" && fail "ssh-login fails: a new identity (host keys) was said though ssh-login failed"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "ssh-login fails: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$conns/preconfigured.nmconnection" ] && grep -q -x 'psk=abcdefgh' "$ap" || fail "ssh-login fails: the Wi-Fi step was not done"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "ssh-login fails: no restart: $(calls)"
[ "$(cat "$tmp/opts")" = ro ] || fail "ssh-login fails: card left writable"
ok "ssh-login that fails: counted, its words and the step's said, the Wi-Fi step still done, the card closed and restarted"

# Standard output and standard error a pipe whose reader is gone (a reset
# started over ssh without a terminal, the reader a process of the login
# that step 8 ends): the reset still runs to its restart.
fresh_card; dirty; reset_run
/bin/rm -f "$tmp/fifo"; mkfifo "$tmp/fifo"
( exec 0<"$tmp/fifo" ) &
LINK705_ROOT="$root" LINK705_LIB="$tmp/lib" LINK705_RUN="$tmp/run" bash "$script" RESET >"$tmp/fifo" 2>&1; rc=$?
wait
/bin/rm -f "$tmp/fifo"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "closed pipe: no restart: exit $rc, $(calls)"
grep -q -x 'psk=abcdefgh' "$ap" || fail "closed pipe: the Wi-Fi step was not done"
[ "$(cat "$tmp/opts")" = ro ] || fail "closed pipe: card left writable"
ok "a reset whose standard output and standard error are a pipe nobody reads any more still does every step and asks for the restart"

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
listing "$root" | but_id | cmp -s - "$tmp/fresh-reset" || fail "fresh: the card changed: $(listing "$root" | but_id | diff "$tmp/fresh-reset" - | head)"
ok "a reset of a fresh card leaves it as it is (nothing made, nothing missing) but for its new machine id and cloud-init's files of the first boot"

# The walks through a directory overwrite only a file of one name and at most
# 1 MiB. A sparse file of 8 MiB in qFT8's directory is removed without being
# overwritten (no dd on it; rm got its first bytes), a file there that is a
# second name of a file outside the card is removed, the outside file byte for
# byte as before; said once as a count, not counted as a failed step.
fresh_card; dirty; reset_run
printf 'FIRST-BYTES' > "$root/var/lib/qft8/.qft8-bridge/big.log"
/bin/dd if=/dev/null of="$root/var/lib/qft8/.qft8-bridge/big.log" bs=1 seek=8388608 2>/dev/null
mkdir -p "$tmp/outside5"; printf 'OUTSIDE-SECRET-KEEP\n' > "$tmp/outside5/kept"
ln "$tmp/outside5/kept" "$root/var/lib/qft8/.qft8-bridge/second"
run RESET
[ "$rc" -eq 0 ] || fail "walk bound: exit $rc: $(cat "$tmp/err")"
grep -q -x 'factory-reset: qFT8 removed' "$tmp/out" || fail "walk bound: the qFT8 step failed: $(cat "$tmp/err")"
grep -E '^dd ' "$tmp/calls" | grep -q -F -e big.log -e '.qft8-bridge/second' && fail "walk bound: a file that does not fit was overwritten: $(grep '^dd ' "$tmp/calls")"
[ "$(head -c 11 "$(removed_as var/lib/qft8/.qft8-bridge/big.log)")" = FIRST-BYTES ] || fail "walk bound: the large file was not removed as it was"
[ "$(cat "$tmp/outside5/kept")" = OUTSIDE-SECRET-KEEP ] || fail "walk bound: the file outside, a second name of one in qFT8's directory, changed"
[ ! -e "$root/var/lib/qft8/.qft8-bridge" ] || fail "walk bound: qFT8's directory is left"
[ "$(grep -c -x "factory-reset: qFT8's directory: 2 files were removed without being overwritten: too large, or with a second name" "$tmp/out")" = 1 ] ||
  fail "walk bound: the count is not said once: $(cat "$tmp/out")"
grep -q -E 'big\.log|\.qft8-bridge/second' "$tmp/out" "$tmp/err" && fail "walk bound: a file's name was said"
links_wiped "walk bound"
/bin/rm -rf "$tmp/outside5"
ok "the walk through qFT8's directory overwrites only a file of one name and at most 1 MiB: a sparse file of 8 MiB and a second name of a file outside the card are removed without being overwritten (the file outside byte for byte as before), said once as a count, the step not failed"

# The guard: a leftover in NetworkManager's directory that is another name of
# the card's own network's file is removed without being overwritten (rm got
# the network whole), and the card's own network is whole afterwards.
fresh_card; dirty; reset_run
ln "$ap" "$conns/link705-ap.nmconnection.Zz99Yy"
run RESET
[ "$rc" -eq 0 ] || fail "ap leftover: exit $rc: $(cat "$tmp/err")"
[ ! -e "$conns/link705-ap.nmconnection.Zz99Yy" ] || fail "ap leftover: not removed"
grep -q -x 'psk=correct horse' "$(removed_as etc/NetworkManager/system-connections/link705-ap.nmconnection.Zz99Yy)" || fail "ap leftover: overwritten before it was removed (that is the card's own network's file)"
grep -q -x 'psk=abcdefgh' "$ap" && grep -q -x 'ssid=76;105;110;107;45;55;48;53;' "$ap" || fail "ap leftover: the card's own network is not whole: $(cat "$ap")"
ok "a leftover in NetworkManager's directory that is another name of the card's own network's file is removed without being overwritten; the card's own network is whole afterwards"

# What remove_secret can leave after a power cut: a netplan file and Imager's
# seed set aside under <name>.XXXXXX. The reset sweeps them, each overwritten.
fresh_card; dirty; reset_run
printf 'network:\n  wifis:\n    wlan0:\n      password: "correct horse"\n' > "$netplan/50-cloud-init.yaml.Ab12Cd"
printf 'password: "correct horse"\n' > "$root/boot/firmware/network-config.Cd34Ef"
ln "$netplan/50-cloud-init.yaml.Ab12Cd" "$tmp/links/np-aside"; ln "$root/boot/firmware/network-config.Cd34Ef" "$tmp/links/seed-aside"
run RESET
[ "$rc" -eq 0 ] || fail "set aside: exit $rc: $(cat "$tmp/err")"
[ ! -e "$netplan/50-cloud-init.yaml.Ab12Cd" ] && [ ! -e "$root/boot/firmware/network-config.Cd34Ef" ] || fail "set aside: a file set aside is left"
links_wiped "set aside"
grep -r -l -F 'correct horse' "$root" && fail "set aside: the Wi-Fi password is still on the card"
ok "a netplan file or Imager's seed file set aside (<name>.XXXXXX, a power cut in remove_secret) is overwritten and removed by the next reset"

# A saved network's file that cannot be overwritten: said without its name.
if [ "$(/usr/bin/id -u)" -ne 0 ]; then
  fresh_card; dirty; reset_run; chmod 400 "$conns/Home WiFi.nmconnection"
  run RESET
  [ "$rc" -eq 1 ] || fail "not overwritten: exit $rc"
  grep -q "a saved network's file could not be overwritten before it was removed" "$tmp/err" || fail "not overwritten: not said: $(cat "$tmp/err")"
  grep -q -i 'home' "$tmp/out" "$tmp/err" && fail "not overwritten: a network's name was said: $(cat "$tmp/err")"
  [ ! -e "$conns/Home WiFi.nmconnection" ] || fail "not overwritten: not removed"
  ok "a saved network's file that cannot be overwritten is said as \"a saved network's file\", never by its name; it is still removed and the step fails"
fi

# A sync before the first fstrim, also when the card's own network was not
# written (its file a link): ext4 gives fstrim only committed freed blocks.
fresh_card; dirty; reset_run; /bin/rm -f "$ap"; ln -s "$tmp/outside/net.nmconnection" "$ap"
run RESET
t=$(line_of '^fstrim '); last_rm=$(grep -n '^rm ' "$tmp/calls" | cut -d: -f1 | while read -r n; do [ "$n" -lt "${t:-0}" ] && echo "$n"; done | tail -1)
s_=$(grep -n '^sync' "$tmp/calls" | cut -d: -f1 | while read -r n; do [ "$n" -gt "$last_rm" ] && [ "$n" -lt "$t" ] && echo "$n"; done | head -1)
[ -n "$t" ] && [ -n "$s_" ] || fail "sync before fstrim: none after the last removal ($last_rm) and before fstrim ($t): $(calls)"
outside_kept "sync before fstrim"
ok "the card is synced after the last removal and before the first fstrim, also when the card's own network was not written"

grep -q -F 'if [ -n "$LINK705_ROOT" ]; then trim_limit=${RESET_TRIM_LIMIT:-60}; else trim_limit=60; fi' "$script" ||
  fail "RESET_TRIM_LIMIT is not honoured only under a made-up root"
grep -q 'RESET_TRIM_LIMIT' <(sed -n '1,/^set -u/p' "$script") || fail "RESET_TRIM_LIMIT is not named in the header"
ok "RESET_TRIM_LIMIT is honoured only under a made-up root (the tests); on the card each fstrim has 60 seconds; the header names it"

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
# Twice: for the seed file, and for fstrim at the end.
[ "$(boot_calls)" = "mount -o remount,rw /boot/firmware|mount -o remount,ro /boot/firmware|mount -o remount,rw /boot/firmware|mount -o remount,ro /boot/firmware|" ] || fail "boot ro: boot mounts: $(boot_calls)"
[ "$(cat "$tmp/boot-opts")" = ro ] || fail "boot ro: the partition was left writable"
rw_at=$(line_of '^mount -o remount,rw /boot/firmware$'); ro_at=$(line_of '^mount -o remount,ro /boot/firmware$')
gone_at=$(line_of '^rm .*/boot/firmware/network-config(\.[A-Za-z0-9]{6})?$')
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
[ "$(boot_calls)" = "mount -o remount,rw /boot/firmware|mount -o remount,ro /boot/firmware|mount -o remount,rw /boot/firmware|mount -o remount,ro /boot/firmware|" ] || fail "boot removal fails: boot mounts: $(boot_calls)"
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
# Only fstrim's remount, at the end: none for the link.
[ "$(boot_calls)" = "mount -o remount,rw /boot/firmware|mount -o remount,ro /boot/firmware|" ] && [ "$(line_of '^mount -o remount,rw /boot/firmware$')" -gt "$(line_of "^mv .*link705-ap")" ] || fail "seed links: the boot partition was remounted for a link: $(boot_calls)"
/bin/rm -rf "$tmp/outside4"
fresh_card; dirty; reset_run
/bin/rm -rf "$root/var/lib/cloud/instances"; mkdir -p "$tmp/outside5/i-9"; echo keep > "$tmp/outside5/i-9/obj.pkl"
ln -s "$tmp/outside5" "$root/var/lib/cloud/instances"
run RESET
[ "$rc" -eq 1 ] && [ "$(cat "$tmp/outside5/i-9/obj.pkl")" = keep ] || fail "instances a link: rc $rc or removed through it"
/bin/rm -rf "$tmp/outside5"
ok "links in place of network-config, an instance directory or the instances directory: not followed, not remounted for, counted"

# --- cloud-init's files of the first boot ---

fresh_card; dirty; reset_run; /bin/rm "$root/etc/cloud/cloud-init.disabled"
run RESET
[ "$rc" -eq 1 ] || fail "cloud-init on: exit $rc"
for f in var/lib/cloud/instances/i-0123/user-data.txt var/lib/cloud/instances/i-0123/network-config.json var/lib/cloud/instances/i-0123/obj.pkl \
  var/lib/cloud/instances/i-0123/handlers/sub/deep.txt var/lib/cloud/data/instance-id var/lib/cloud/data/result.json; do
  [ -f "$root/$f" ] || fail "cloud-init on: $f was removed"
done
grep -q -F 'cloud-init is not switched off' "$tmp/err" || fail "cloud-init on: not said: $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "cloud-init on: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$conns/preconfigured.nmconnection" ] && grep -q -x 'psk=abcdefgh' "$ap" || fail "cloud-init on: the rest of the Wi-Fi step was not done"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "cloud-init on: no restart"
ok "cloud-init not switched off (no /etc/cloud/cloud-init.disabled): none of its files is touched, said, counted; the rest done, restarted"

fresh_card; dirty; reset_run
mkdir -p "$tmp/outside6/d"; echo keep > "$tmp/outside6/f"; echo keep > "$tmp/outside6/d/g"
ln -s "$tmp/outside6/f" "$root/var/lib/cloud/instances/i-0123/handlers/link-f"
ln -s "$tmp/outside6/d" "$root/var/lib/cloud/data/link-d"
mkfifo "$root/var/lib/cloud/instances/i-0123/a-fifo"
run RESET
[ "$rc" -eq 1 ] || fail "cloud links: exit $rc"
[ ! -e "$root/var/lib/cloud/instances/i-0123/handlers/link-f" ] && [ ! -L "$root/var/lib/cloud/instances/i-0123/handlers/link-f" ] || fail "cloud links: a link to a file was not removed"
[ ! -L "$root/var/lib/cloud/data/link-d" ] || fail "cloud links: a link to a directory was not removed"
[ "$(cat "$tmp/outside6/f")" = keep ] && [ "$(cat "$tmp/outside6/d/g")" = keep ] || fail "cloud links: a link's target was changed"
[ -p "$root/var/lib/cloud/instances/i-0123/a-fifo" ] || fail "cloud links: the fifo was removed"
grep -q -F "$root/var/lib/cloud/instances/i-0123/a-fifo" "$tmp/err" || fail "cloud links: the fifo is not named: $(cat "$tmp/err")"
[ ! -e "$root/var/lib/cloud/instances/i-0123/user-data.txt" ] || fail "cloud links: the plain files were not removed"
/bin/rm -rf "$tmp/outside6"
ok "cloud-init's files: a symbolic link there is removed as a link (its target untouched); a fifo is left, named, counted; the plain files still go"

# --- qFT8's home: the skeleton's files again ---

fresh_card; dirty; reset_run
echo keep > "$tmp/outside/home-target"; ln -s "$tmp/outside/home-target" "$root/var/lib/qft8/.link-out"
run RESET
[ "$rc" -eq 0 ] || fail "qft8 home: exit $rc: $(cat "$tmp/err")"
[ "$(cd "$root/var/lib/qft8" && ls -A | tr '\n' ' ')" = ".bashrc .profile " ] || fail "qft8 home: holds $(cd "$root/var/lib/qft8" && ls -A | tr '\n' ' ')"
[ "$(cat "$tmp/outside/home-target")" = keep ] || fail "qft8 home: a link's target was changed"
[ ! -e "$root/opt/qft8" ] && [ ! -L "$root/opt/qft8" ] || fail "qft8 home: the empty /opt/qft8 is left"
/bin/rm -f "$tmp/outside/home-target"
fresh_card; dirty; reset_run; echo 'the owner put this here' > "$root/opt/qft8/notes"
run RESET
[ "$rc" -eq 0 ] && [ -f "$root/opt/qft8/notes" ] || fail "qft8 home: a /opt/qft8 that is not empty was removed (rc $rc)"
ok "qFT8's home: every entry that is not an entry of /etc/skel goes (a link as a link, its target untouched), the skeleton's entries stay as they are; /opt/qft8 goes when it is empty and stays when it is not"

fresh_card; dirty; reset_run; /bin/rm -rf "$root/etc/skel"
run RESET
[ "$rc" -eq 0 ] || fail "no skel: exit $rc: $(cat "$tmp/err")"
[ -f "$root/var/lib/qft8/.cache-x" ] && [ -d "$root/var/lib/qft8/.java" ] || fail "no skel: the home was changed beyond qFT8's own files"
[ ! -e "$root/var/lib/qft8/.qft8-bridge" ] && [ -z "$(ls -A "$root/var/lib/qft8/.cache")" ] || fail "no skel: qFT8's own files were not removed"
grep -q -F '/etc/skel' "$tmp/out" || fail "no skel: not said: $(cat "$tmp/out")"
fresh_card; dirty; reset_run; /bin/rm -rf "$root/etc/skel"; mkdir -p "$tmp/outside7"; echo x > "$tmp/outside7/.cache-x"; ln -s "$tmp/outside7" "$root/etc/skel"
run RESET
[ "$rc" -eq 0 ] && [ -f "$root/var/lib/qft8/.cache-x" ] || fail "skel a link: the home was changed beyond qFT8's own files (rc $rc)"
/bin/rm -rf "$tmp/outside7"
ok "/etc/skel missing or a symbolic link: nothing of qFT8's home is touched but qFT8's own files, said, not a failure"

# --- the card's unused space ---

trims() { grep -E '^fstrim ' "$tmp/calls" | tr '\n' '|'; }
unused_said='factory-reset: unused space not dropped: old contents may still be found on the SD card with tools'
fresh_card; dirty; reset_run
run RESET
[ "$(trims)" = "fstrim $root/|" ] || fail "fstrim: calls $(trims)"
grep -q -x "factory-reset: the card's unused space was dropped" "$tmp/out" || fail "fstrim: not said: $(cat "$tmp/out")"
[ "$(line_of '^fstrim ')" -gt "$(line_of "^mv .*link705-ap\\.nmconnection\\.[A-Za-z0-9]+ $ap\$")" ] || fail "fstrim: before the Wi-Fi step: $(calls)"
[ "$(line_of '^fstrim ')" -lt "$(line_of '^mount -o remount,ro /$')" ] || fail "fstrim: not before the card was closed: $(calls)"
fresh_card; dirty; reset_run; echo ro,relatime > "$tmp/boot-opts"
run_boot RESET
[ "$rc" -eq 0 ] || fail "fstrim, boot: exit $rc: $(cat "$tmp/err")"
[ "$(trims)" = "fstrim $root/|fstrim /boot/firmware|" ] || fail "fstrim, boot: calls $(trims)"
rw2=$(last_of '^mount -o remount,rw /boot/firmware$'); ro2=$(last_of '^mount -o remount,ro /boot/firmware$'); tb=$(line_of '^fstrim /boot/firmware$')
[ -n "$rw2" ] && [ "$rw2" -lt "$tb" ] && [ "$tb" -lt "$ro2" ] || fail "fstrim, boot: not made writable for it and read-only again: $(calls)"
[ "$(cat "$tmp/boot-opts")" = ro ] || fail "fstrim, boot: the boot partition was left writable"
[ "$(line_of '^fstrim /boot/firmware$')" -gt "$(line_of "^fstrim $root/\$")" ] || fail "fstrim, boot: not after the root"
grep -q -x "factory-reset: the card's unused space was dropped" "$tmp/out" || fail "fstrim, boot: not said"
ok "the unused space: fstrim of the root, then of the boot partition (made writable for it and read-only again), after the Wi-Fi step and before the card is closed; a boot partition that is not a separate mount is not trimmed; said"

for what in fails hangs; do
  fresh_card; dirty; reset_run; echo ro,relatime > "$tmp/boot-opts"; : > "$tmp/fstrim-$what"
  RESET_TRIM_LIMIT=1 run_boot RESET
  [ "$rc" -eq 0 ] || fail "fstrim $what: exit $rc: $(cat "$tmp/err")"
  [ "$(grep -c -x -F "$unused_said" "$tmp/err")" = 1 ] || fail "fstrim $what: the fixed line not said once: $(cat "$tmp/err")"
  grep -q 'failed' "$tmp/err" && fail "fstrim $what: counted as a failed step: $(cat "$tmp/err")"
  grep -q "unused space was dropped" "$tmp/out" && fail "fstrim $what: said to be dropped"
  [ "$(cat "$tmp/boot-opts")" = ro ] || fail "fstrim $what: the boot partition was left writable"
  [ "$(tail -n 1 "$tmp/out")" = "factory-reset: done; the card restarts as Link-705" ] || fail "fstrim $what: last line: $(tail -n 1 "$tmp/out")"
  [ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "fstrim $what: no restart: $(calls)"
done
fresh_card; dirty; reset_run; /bin/mv "$tmp/bin/fstrim" "$tmp/fstrim.away"
LINK705_ROOT="$root" LINK705_LIB="$tmp/lib" LINK705_RUN="$tmp/run" PATH="$tmp/bin:/usr/bin:/bin" bash "$script" RESET >"$tmp/out" 2>"$tmp/err"; rc=$?
/bin/mv "$tmp/fstrim.away" "$tmp/bin/fstrim"
[ "$rc" -eq 0 ] && [ "$(grep -c -x -F "$unused_said" "$tmp/err")" = 1 ] || fail "no fstrim: rc $rc, said $(cat "$tmp/err")"
[ "$(tail -n 1 "$tmp/calls")" = "systemd-run --on-active=2 --collect systemctl reboot" ] || fail "no fstrim: no restart"
fresh_card; dirty; reset_run; : > "$tmp/fstrim-fails"; : > "$tmp/under-fails"
run RESET
[ "$rc" -eq 1 ] && [ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 1 step failed; the card restarts" ] || fail "fstrim fails with another step: rc $rc, $(tail -n 1 "$tmp/err")"
ok "fstrim that fails, hangs (ended after its limit) or is missing: the fixed line once on standard error, not counted (exit 0 when nothing else failed, the count unchanged when something did), the boot partition read-only again, the restart still asked for"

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

fresh_card; dirty; reset_run; listing "$root" > "$tmp/before"; echo active > "$tmp/varanny-active"
run RESET
[ "$rc" -eq 1 ] || fail "varanny running: exit $rc"
grep -q -x 'set-mode standby' "$tmp/calls" || fail "varanny running: set-mode not run"
grep -q 'Varanny is still running; nothing was removed' "$tmp/err" || fail "varanny running: not said: $(cat "$tmp/err")"
untouched "varanny running"
ok "when link705-varanny still runs after standby: exit 1, said, nothing removed, no restart"

fresh_card; dirty; reset_run; listing "$root" > "$tmp/before"; echo active > "$tmp/hamlib-active"
run RESET
[ "$rc" -eq 1 ] || fail "hamlib running: exit $rc"
grep -q -x 'set-mode standby' "$tmp/calls" || fail "hamlib running: set-mode not run"
grep -q -x 'factory-reset: Hamlib Streaming is still running; nothing was removed' "$tmp/err" || fail "hamlib running: not said: $(cat "$tmp/err")"
untouched "hamlib running"
ok "when link705-hamlib still runs after standby: exit 1, said, nothing removed, no restart"

fresh_card; dirty; reset_run; update_run_files; listing "$root" > "$tmp/before"; listing "$tmp/run" > "$tmp/run-before"; echo active > "$tmp/update-active"
run RESET
[ "$rc" -eq 1 ] || fail "update running: exit $rc"
grep -q 'an update is in progress' "$tmp/err" || fail "update running: not said: $(cat "$tmp/err")"
grep -q -E '^(set-mode|flock)' "$tmp/calls" && fail "update running: went on: $(calls)"
untouched "update running"
listing "$tmp/run" | cmp -s - "$tmp/run-before" || fail "update running: the run directory changed"
ok "with link705-update.service active: exit 1, 'an update is in progress', before standby, nothing removed"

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
[ "$(tail -n 1 "$tmp/err")" = "factory-reset: finished with 4 steps failed; the card restarts" ] || fail "directory links: last line: $(tail -n 1 "$tmp/err")"
[ ! -e "$root/opt/qft8/current" ] || fail "directory links: qFT8 was not removed"
/bin/rm -rf "$tmp/outside3"
ok "the directory of the settings, the saved networks, netplan or the sound levels a symbolic link: nothing under it removed or written, named, counted (4 steps, the GPS one among them); qFT8 still removed"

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
