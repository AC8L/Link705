# Pi setup

The Raspberry Pi Zero 2 W does two jobs, one at a time. It runs qFT8's own bridge, so that qFT8 on the client can work the Lab599 TX-500MP over Wi-Fi (section "qFT8 bridge" below). And it runs `link705d`, which presents the radio to the network as an Icom IC-705, for RadioMail 2. `make card-install` and `make deploy` cross-compile the programs on the Mac and copy them over SSH; `install.sh`, run on the Pi itself, installs Go there if it is missing or too old and builds them on the Pi. The card is set up with `make card-install` (section 4) and then run from its web pages (section 5).

## 1. SSH key on the Mac

The Pi accepts SSH logins by key only, so the Mac needs a key pair before the card is flashed. Skip this if `~/.ssh/id_ed25519.pub` already exists.

```
ssh-keygen -t ed25519 -C "mac-to-link705"      # accept the default location, set a passphrase
ssh-add --apple-use-keychain ~/.ssh/id_ed25519  # store the passphrase in the Keychain
```

- `~/.ssh/id_ed25519` is the private key. It never leaves the Mac and is never committed.
- `~/.ssh/id_ed25519.pub` is the public key. This is the file Imager puts on the Pi.

To have the key load from the Keychain after a reboot, add this at the end of `~/.ssh/config`:

```
Host *
  AddKeysToAgent yes
  UseKeychain yes
```

The key must be loaded (`ssh-add -l` lists it), because `make card-install`, `make deploy`, `make logs` and `make probe` all run `ssh` and would otherwise stop at a passphrase prompt.

## 2. Flash the card

Use Raspberry Pi Imager (version 2 or newer) with these choices:

- Device: Raspberry Pi Zero 2 W
- OS: Raspberry Pi OS Lite (64-bit)
- Hostname: `link705`
- Username: `pi`
- Wi-Fi: your home network (enter the name and password in Imager only; they are never stored in this repository)
- Remote access: enable SSH with **public-key authentication only** (no password login). Imager looks in `~/.ssh` and offers the `.pub` files it finds; choose `id_ed25519.pub`, or browse to it.
- Raspberry Pi Connect: optional, see below.

Boot the Pi and wait a minute or two for it to join the network.

### Raspberry Pi Connect (optional)

Raspberry Pi Connect gives a shell on the Pi from a browser at connect.raspberrypi.com, signed in with a Raspberry Pi ID. On Raspberry Pi OS Lite it offers the remote shell only, with no screen sharing. Imager can sign the Pi in while flashing.

- Use it as a way in when the card's `.local` name does not resolve or SSH is not working. The `make` targets do not use it; they need SSH.
- It reaches the Pi from the internet through Raspberry Pi's service. The emulator itself is meant for the home network only, so treat Connect as an admin back door and turn it off when it is not needed.
- On the Pi: `rpi-connect status` shows whether it is signed in, `rpi-connect off` and `rpi-connect on` disable and enable it, `rpi-connect signout` removes the Pi from the account.
- The remote shell runs as the `pi` user's own service. If it is unavailable while nobody is logged in, run `loginctl enable-linger` once on the Pi. That linger does not bring a sound server with it: the card runs none, and the installer switches PipeWire and WirePlumber off for every user (masked, and the running ones ended), so that no user's sound server sets its own level on the radio's sound card.

### Managing the key later

- On the Pi the allowed keys are in `/home/pi/.ssh/authorized_keys`, one line per key. Deleting a line revokes that key.
- Another computer: create a key there, then append its `.pub` line to that file from a machine that already has access.
- Replacing the key: create the new one, `ssh-copy-id -i ~/.ssh/<new>.pub pi@<bridge-name>.local`, confirm it logs in, then delete the old line on the Pi.
- A lost private key locks SSH out, because password login is off. Raspberry Pi Connect, if enabled, still gives a shell to add a new key; otherwise re-flash the card. Keep `~/.ssh` in the Mac's backup.
- After a re-flash the Pi has a new host identity and `ssh` warns that the host changed. Clear the old entry with `ssh-keygen -R <bridge-name>.local` (and `ssh-keygen -R link705.local` for a card set up before the address followed the bridge's name).

## 3. Verify

```
ssh pi@link705.local uname -m
```

Before the card is installed it answers at the host name the system has (`link705` above). Once installed it answers at the bridge's name with `.local` instead (shown on the Main page; on a fresh card `link705`, so `link705.local` goes on working until a name of one's own is set): once a name is set, use `ssh pi@<bridge-name>.local` and `make PI=pi@<bridge-name>.local ...`. On the card's own network `10.42.0.1` always works.

Expected output: `aarch64`.

## 4. The loop

```
make card-install         # set up the card, or bring it up to date; then reboot it once
make deploy               # build + install link705d and benchprobe, restart link705d if it is running
make logs                 # follow the journal; expect "link705d starting" and "transmit disabled"
make probe                # run the bench probe on the Pi, copy results to bench/<YYYYMMDD-HHMM>/
```

The targets run `sudo` on the Pi over SSH, some of them with no terminal to type a password into. Cards written with Imager 2 ask for a password for `sudo` by default (see `docs/bench-results.md`, "Surprises"); passwordless `sudo` for `pi` was set by hand on the cards used so far.

`make card-install` builds the arm64 programs, copies them, `deploy/`, the web program, the scripts it needs and the card's version (`VERSION`) to `/var/tmp/link705-install` on the Pi, and runs the installer, `scripts/install-card.sh`, there as root. On a stock Raspberry Pi OS Lite card it:

- installs the programs (`link705d`, `benchprobe`), the helpers the pages use, the web pages, the systemd units and a `sudo` rule for the pages (checked with `visudo` before it is put in force);
- installs the packages it needs and makes the users `link705`, `qft8` (the bridge) and `link705web` (the pages); `pi` joins the `dialout` and `audio` groups;
- switches the sound server off for every user: PipeWire and WirePlumber are masked for all users, stopped in each user manager that runs (sockets first, so that nothing starts them again before the reboot) and the ones still running are ended (the card needs none, and a user's own would set its level on the radio's sound card);
- makes `/etc/link705/config.json` and `/etc/link705/qft8-bridge.env` from the examples if they are not there;
- makes `/etc/link705/sound-saved`, the list of sound devices whose levels the owner saved on the Sound page, if it is not there: empty on a fresh card and in the image (every USB sound device gets the card's default levels), and on a card brought up to date from before this list, with every device that has levels stored in `/var/lib/alsa/asound.state`, so that levels saved before stay as they are (it says so in one line). A file that is there is kept; one that is a link, or not a plain file, is left as it is and said;
- installs the udev rule and the unit that put the card's default sound levels in force when a USB sound device appears (`/etc/udev/rules.d/90-link705-sound-defaults.rules`, `link705-sound-defaults.service`, see "Sound page"), and puts them in force once at the end of the run;
- writes the card's own network, `Link-705` (section 5);
- sets up the read-only card, which takes effect at the next reboot (section 6);
- sets the sound card's transmit and receive levels and stores them, on a card whose settings name the sound card (a fresh card's do not: it says "no sound card is named ...: sound levels left as they are");
- starts the pages, and restarts a bridge or emulator that is running.

It switches neither mode on: a new card starts in standby, and the bridge is switched on from the Main page once qFT8 is installed. The bridge needs no radio settings. qFT8 is not installed by it, and nothing downloads qFT8 by itself: install it with the button on the qFT8 page (section 5). Reboot the card once afterwards; from then on it is read-only.

`make card-install` is safe to run again, also on a card that is already set up and read-only. It makes the card writable for the run and read-only again at the end, printing "The card was read-only: writable for this run." and "The card is read-only again.". It keeps the settings, the saved networks, the card's own network as saved on it, the Wi-Fi page's switch, the chosen mode, qFT8 and the bridge's password, and adds any settings key a newer version needs. On the spare card the second run took 69 seconds. It leaves its copy in `/var/tmp/link705-install` on the Pi (20 to 30 MB). Log out and back in on the Pi after the first run so `pi` picks up its new groups; `make probe` needs them to open the serial ports and the sound card.

`make deploy` builds the arm64 programs, installs them to `/usr/local/bin/` and restarts `link705d` if it is running. On the read-only card it makes the card writable for the copy and read-only again after. The `PI` variable (default `pi@link705.local`, right for a card not yet brought up to date and for any card whose bridge has no name set) can be overridden, and must be once the card answers at its bridge's name: `make logs PI=pi@<bridge-name>.local`, or `make logs PI=pi@192.0.2.10`.

## 5. The pages

The card has four web pages, Main, Wi-Fi, Sound and qFT8, for a phone or a computer on the same network as the card. There is no login: anyone on that network can use them. A fifth, Initialize, chooses the one radio the IC-705 emulator talks to; it is hidden with the emulator until the emulator is built, and its address answers "This page comes back with the IC-705 emulator.".

- **On the home network:** `http://<bridge name>.local` (the bridge's name with `.local`, shown on the Main page; a fresh card's is `link705`), or the card's IP address on that network.
- **On the card's own network:** `http://10.42.0.1`, or `http://<bridge name>.local`.

The card's address follows the bridge's name: changing the name on the Main page changes it at once (nothing is written for it, and the system's own host name is not changed). A host name set in Raspberry Pi Imager or with the image build's `--hostname` does not change the address either: after installation the card answers at `link705.local`, or at `<bridge name>.local` once the bridge has a name; that host name is only the name the card gives the router. If two cards on one network have the same name, the second answers at `<name>-2.local`; the Main page shows the address that really works. The pages answer only under the card's own names: that address and its IP addresses (the system's `link705.local` only while avahi gives no name, since the card then no longer answers it). Under any other name they refuse and list the names to use. The pages carry the card's mark, a suspension bridge, as the title's picture and the tab icon; adding a page to a phone's home screen uses it as the icon.

### The card's own network

The switch on the Wi-Fi page decides what the card is at every boot (it is kept in `/etc/link705/wifi-mode`):

- **Access Point**, as shipped: the card is a network of its own at once, whatever networks it has saved. A network set in Raspberry Pi Imager is saved but not joined until the switch is on Wi-Fi Client.
- **Wi-Fi Client:** the card joins one of the Wi-Fi networks it has saved. If it has none, or has joined none of them after 60 seconds, it becomes a network of its own instead, until the next boot; the switch stays on Wi-Fi Client.

A card that has no setting of the switch yet and is on a saved Wi-Fi network while the installer runs (`make card-install`, `install.sh`) is set to Wi-Fi Client by the installer, so it stays on that network: a card brought up to date from a version without the switch, or a stock card set up over its Wi-Fi. The installer says so ("the Wi-Fi page's switch was set to Wi-Fi Client"). A card made from the image, and one that is on its own network, on a wired one only or on none during the run, is an Access Point.

The card's own network:

- name `Link-705`, password `abcdefgh` as shipped (WPA2, channel 6); the card is at `10.42.0.1` and gives the client an address;
- no internet on it; qFT8 on the client still works the bridge over it.

The shipped password is public: anyone who has the image knows it. The Wi-Fi page says so and asks for it to be changed. The card stays on the network it chose until the next boot.

Every page ends with a strip showing the card's version, the owner's callsign and the year, for example `ver 1.0 AC8L ©2026`; the version is the repository's `VERSION` file, installed as `/usr/local/share/link705/version`.

### Main page

- The line under the title says which network the card is on, and whether the card is read-only.
- **qFT8 Bridge** ("for qFT8 on a phone, tablet or computer"), with a status edge (green on, grey-blue off, red failed), a switch, and its state in words under the name: **Bridge is On** (green), **Bridge is Off** (followed by "· switch it on to use the radio from qFT8" when the switch can be used), or **Bridge has failed** (red). The line under the title on every page says the same words between the network and the SD card (for example `on "HomeWiFi" · Bridge is Off · SD card is read-only`). "Off = standby: nothing holds the radio. The choice is kept across reboots." A bridge that has failed is red, with its reason, and offers "Switch off" and "Try again". The IC-705 emulator's row is hidden until the emulator is built.
- The bridge's switch is greyed out while qFT8 is not installed ("install it on the qFT8 page"; "qFT8 is being installed" or "qFT8 is being removed" while it is), and for nothing else.
- **SSH login** (only on a card flashed from the image; a card set up with the installer keeps its owner's login and SSH, and has no such box). Out of the image SSH is off and the login `pi` has no password: nobody can log in, and nobody needs to, because everything is on these pages.
  - **Generate** makes a password for the login (16 letters and digits in four groups, without the characters that are easily mixed up), switches SSH on, now and at every boot, and shows the password **once**, with the command to log in (`ssh pi@<address>`). The card keeps only the password's hash and cannot show it again. `sudo` on the card asks for the same password.
  - It is generated **only once**. The card's pages ask nobody who they are, so a button that makes a new password would give a login to anyone on the same network. After "Generate" the button is gone, and the helper refuses a second time whatever a browser sends. **A forgotten password is replaced only after a factory reset**: after it SSH is off, the password is locked, and "Generate" is there once more. (A factory reset is open to anyone on the network too, but it empties the card and restarts it as "Link-705": it cannot go unnoticed.)
  - **Switch SSH off** stops SSH, now and at every boot, and keeps the password; **Switch SSH on** brings it back with the same password. Neither shows or changes anything secret.
  - Images up to 1.0-Beta2 shipped with SSH on and a public login (`pi` / `raspberry`). On a card from one of them the box is there too. While its login still has that password the box says so ("The login pi still has the public password of the image this card was made from (raspberry)."), and "Generate" replaces it, once; "Switch SSH off" closes SSH. The card knows the public password by the record the old image left in `/etc/link705/default-login`, which a factory reset keeps; the reset locks the password.
  - The box is the only place on the pages that speaks about SSH: there is no notice of it at the top of the Main page, and a second "Generate" sent by a browser (a reloaded page) simply gets the page again.
  - The login is the one the image names in `/etc/link705/ssh-login` (`user=pi`; on older images `/etc/link705/default-login`). The helper is `/usr/local/lib/link705/ssh-login generate | on | off | reset`; `reset` is the factory reset's word.
- **Enter in qFT8 on the client:** the **Address** (the bridge's name with `.local`, as avahi answers it, and the card's IP address on its network, for example `tx-500mp.local or 192.168.1.5`), the **Password** (behind "Show") and the **Bridge name**, then "qFT8 finds the bridge by its name on the same network. If it does not, type the address by hand. Then the password. In qFT8, choose your radio's type, its port and its sound device. The card passes every radio that is plugged in through to the client. Sound levels are on the Sound page." What to choose for a TX-500MP is under "Client settings" below, with its two warnings: select DIG by hand, and never select a CW mode.
- **The bridge's password:** "Show" shows it. "New password" asks first, then qFT8 makes a new one and the old one stops working: every client has to be given the new one. "Set password" takes a password of one's own: "8 to 64 characters: letters, digits and - _ . + = @ % : , / ! ? * ^ ~". qFT8 does not keep a password it is given, so the card keeps it (in `/etc/link705/bridge-password.env`, readable by root only) and gives it to qFT8 at every start; "New password" forgets it. For either, the bridge is stopped and started again if it was running. "New password" and "Set password" stay disabled until qFT8 is installed.
- **The bridge's name:** "Bridge name" under the password forms, filled with the name set, or empty with the card's own name (`link705`, the same on every card) shown in grey; "Set name" saves it: "1 to 32 letters, digits or -. Leave it empty for the card's own name (...). The bridge restarts, and in qFT8 the bridge is then found under its new name." The first and the last character must be a letter or a digit (what a host name allows); a name set earlier that does not fit stays as it is until a new one is set. Saving restarts a running bridge (its stop returns the radio to receive); one that is off stays off. No question is asked first, and the form is there whether or not qFT8 is installed. It is refused, with the card unchanged, while qFT8 is being installed or removed. Every card starts as `link705`: with two cards on one network, give each its own name on the Main page (until then the second one's address is what its Main page shows, for example `link705-2.local`).
- **Reboot** and **Shut down**, each asked first. After a shutdown the card stays off until its power is unplugged and plugged in again.
- **Factory reset** (in red, beside them) puts the card back as a fresh install leaves it, with your login kept, without reflashing the SD card, and restarts it as its own network "Link-705" with the password "abcdefgh". Its own page asks first: type RESET (in capital letters) and press "Reset the card". The answer comes before the card restarts; join "Link-705" about a minute later and open http://10.42.0.1. It cannot be undone.
  - It removes: qFT8 and its bridge password; a password of one's own; the radio check; the stored sound levels; every saved Wi-Fi network, whatever its file is called (in `/etc/NetworkManager/system-connections`, all but the card's own network); every netplan file that holds a Wi-Fi network (the one set in Raspberry Pi Imager among them); Imager's `/boot/firmware/network-config` and cloud-init's copies of it in `/var/lib/cloud/instances/*/` (`network-config.json`, `obj.pkl`), which hold that network's password; half-written copies of the settings files left by a power cut; and what the first boot left on the SD card itself under the in-memory `/var/log` and `/var/lib/NetworkManager`, which a removal on the running card never reaches: the logs from before the card became read-only, every file of them (cloud-init's, where `cloud-init.log` holds the network set in Imager, with its password, and the login's password hash; the journal; the login records `wtmp`, `btmp` and `lastlog`, which hold the addresses the card was logged into from; dpkg's and apt's), and NetworkManager's state (leases, the networks seen), all but `NetworkManager-intern.conf`. The bridge's settings and `config.json` are put back as shipped, and the list of sound devices saved on the Sound page (`/etc/link705/sound-saved`) is emptied: every USB sound device gets the card's default levels again.
  - A card installed before this version still holds its first boot's logs, cloud-init's with the Wi-Fi password given in Imager, until it is brought up to date: the installer run again, or a factory reset with this version.
  - On a card flashed from the image it switches SSH off and locks the login's password, as the image ships: a new password can then be generated on the Main page, once. This is the way out of a forgotten SSH password. Keys in `authorized_keys` are kept, and work again once SSH is on.
  - It keeps: the card's software, its users (Imager's `user-data` and `meta-data` included), the SSH access of a card set up with the installer, the read-only setup, the rest of cloud-init's files, and netplan files without a Wi-Fi network (a wired network).
  - It removes files; it does not wipe the card's free space, so someone with tools could still find old contents. To hand a card to a stranger, flash it again.

### Wi-Fi page

- **Wi-Fi mode:** a switch between **Access Point** and **Wi-Fi Client**. The page shows one side at a time: on Access Point "The card's own network", on Wi-Fi Client "Wi-Fi networks nearby" and "Saved Wi-Fi's".
  - Moving the switch never changes the card and never reboots it: it only shows the other side of the page, and "Not saved yet" under it while that side is not what the card is. The card changes, and reboots, only with the "Save and reboot" button of the side shown; each side has one.
  - To make an Access Point a Wi-Fi Client: move the switch to Wi-Fi Client and press "Save and reboot" in "Wi-Fi networks nearby". With a network saved, the name and the password can stay empty: the card joins a network it has saved. A name and a password are needed only for a network that is not saved yet (always, when none is).
  - To make a Wi-Fi Client an Access Point: move the switch to Access Point and press "Save and reboot" in "The card's own network". The password can stay empty: the card keeps the one it has. The card comes back as its own network; the saved networks are kept. This also works when the card could not join a network and is its own network for now; the page then says so.
  - "Save and reboot" with nothing to save (the card is already what the side shows, and nothing was filled in) says so and does not reboot.
- **Wi-Fi networks nearby** (Wi-Fi Client): under "Wi-Fi SSID's Found Nearby" the networks found, strongest first, to pick from, or "or type its name" for one that is not listed; its password (8 to 63 characters); "Save and reboot". "Scan again" looks for networks now. While the card is its own network it may not be able to look for others, and the list is then from when it started. After a boot onto a saved network the list is short (one name on the spare card) until "Scan again" is pressed. If the card cannot join the network (a wrong password, out of range), it comes back as its own network.
- **The card's own network** (Access Point): "Wi-Fi SSID", its name now, and "Wi-Fi Password", drawn as dots until "Show" is pressed; then a form for a new name ("Wi-Fi SSID Name") and a new password (empty keeps the one it has), in force after the reboot that follows.
- **Saved Wi-Fi's** (Wi-Fi Client, when there is one): the card keeps up to 15 networks (one set in Raspberry Pi Imager counts), and the box says how many are saved ("3 of 15 saved."). With 15 saved, another is refused until one is forgotten; one of the 15 can always be saved again, for a new password. As a Wi-Fi Client the card joins whichever saved network is in reach. Each has "Forget", which takes about ten seconds. For the network the card is on now the button is "Forget and reboot", with a note saying what follows: the card restarts and joins another saved network; when it was the only one saved, the switch goes to Access Point and the card comes back as its own network.

### Sound page

The levels of every USB sound device that is plugged in, read from the device each time the page is opened. A radio's sound device works both ways: **playback** is the sound going to the radio, which the radio transmits (the transmit level), and **capture** is the sound coming from the radio, which qFT8 decodes (the receive level). The table has one column of levels, headed "Level %": beside each level the page says which way it goes, "to the radio (transmit)" for a playback level and "from the radio (receive)" for a capture level; a control with both sides shows two lines in its row, each with its note, and a line with only a switch on a control that shows one line has none. Too much playback distorts the signal on the air. The card's default of 100 % may be too much for a radio other than the TX-500MP: lower it with the radio on a dummy load; where qFT8 can set the device's level itself, qFT8's own transmit level (below) is the one to lower.

- **What each control is**, decided in one place for the defaults and the page (`sound_roles` in `card-lib.sh`): a control named `Auto Gain Control` or `AGC` (any letter case) is AGC and nothing else; a control with no level of any kind (only switches, such as a `Loopback` switch) is left alone and shown as it is; of the rest, a control with a playback side (a level or a switch) and no capture side is an output (`Speaker`); one with a capture side (a level or a switch) and no playback side is an input; one with both is an input whose playback side is the monitor (`Mic`), but only when the card has an output with a playback level. On a card with no such output the playback side of that control is the card's only way out (ALSA joins a device's "PCM Playback" and "PCM Capture" into one control `PCM` when both carry the same name), so it is treated as an output and its capture side as an input, and nothing is a monitor. This holds only when every control the card lists could be read. If one could not (amixer cannot be given its name or cannot show it, or a control is listed twice), it cannot be told whether such a control's playback side is a monitor or the card's only way out: its playback side is left as it is, neither turned up nor down, saved device or not, and the Sound page shows it so that you can set it yourself; its capture side gets the input's default, the other controls get their defaults, and the defaults say which device in one line.
- **The card's defaults:** a USB sound device whose levels were never saved is set to them each time it is found: when it is plugged in, at every boot (after ALSA has restored its stored levels) and before every start of the bridge. An output 100 % and its switch on; an input 100 % and its switch on; the monitor 0 % and off; AGC off. Nothing else is touched (a switch-only control neither), and a sound card that is not USB never is. Each change is said in the card's log, for example "bridge-levels: sound card 1 (Device), control Speaker: playback set to 100 %". Nothing is written to the SD card: the defaults are put in force again each time, until the levels are saved.
- **Save** makes the levels shown the ones kept from then on: the device's ALSA id is added to `/etc/link705/sound-saved`, ALSA restores its levels at every boot, and the defaults leave it alone but for its monitor. If that file is there but cannot be read, no level is changed on any device. A factory reset empties that list.
- **The monitor** (on the LiNK500MP: the `Mic` playback level and switch) feeds the radio's receive sound back into the transmit sound, and nothing on this card uses it. The page does not show it, and the card keeps it at 0 % and off on every USB sound device, saved or not: it is the one thing the defaults change on a saved device. The page says: "A device's monitor (the playback level of an input, which feeds the radio's receive sound back into the transmit sound) is not used here: the card keeps it off." On a card at the bench, the `Mic` playback set to 100 % and on, with the capture at 0 % and `Speaker` at 29 %, gave 0 W.

- **One box per device:** its name, its ALSA id and the USB port it is plugged into (for example "Device · USB port 1-1.2"), and a row for each control that has something to set: a number from 0 to 100 for its playback level and for its capture level, and an "on" box for each of its switches. **Save** sets them all and keeps them across reboots.
- **The LiNK500MP's sound chip** (ALSA id `Device`, "USB PnP Sound Device") has three controls: `Speaker`, a playback level and switch, which is the transmit level; `Mic`, a playback level and switch and a capture level and switch, whose capture level is the receive level (on the spare card it received with the capture at 100 % and its switch on) and whose playback side is the monitor (not shown on the page); and `Auto Gain Control`, a switch only, off by the card's defaults. A fresh card found `Speaker` at 29 % (the TX-500MP gives 0 W at 40 % and below), the `Mic` capture at 0 % and `Auto Gain Control` on: the defaults put that right.
- **The first Save on a card whose settings name the bridge's own levels** (a card set up before 2026-12-01, or by hand: see "The radio the card looks after") empties the five keys `QFT8_SOUND_CARD`, `QFT8_LEVEL_CONTROL`, `QFT8_CAPTURE_CONTROL`, `QFT8_SPEAKER_LEVEL` and `QFT8_CAPTURE_LEVEL`, and says "sound: from now on the levels on this page are the ones in force; the bridge no longer sets its own before a start". Without that, the bridge would set its own levels again at its next start. The return to receive (`QFT8_RX_COMMAND`, `QFT8_CAT_DEVICE`, `QFT8_CAT_BAUD`) is never touched.
- **qFT8's own transmit level** (1 to 100, `QFT8_TX_VOLUME`): "qFT8 sets the playback level of the sound device it uses to this each time it starts transmitting, where the device lets it. Where it cannot (the LiNK500MP's sound chip is one), the device's own level above is what counts. The card's default is 100; qFT8's own usual is 70. Saving restarts the bridge if it is running." A fresh card, the image and a factory reset have 100; a card brought up to date keeps the value it has.
- If the page says "The sound devices have changed since the page was drawn. Look again.", a device was plugged in or out: open the page again. Nothing was changed.

### Initialize page

The Initialize page is not shown until the IC-705 emulator is built; the bridge does not use it. It comes back with the emulator: the radio's model, its CAT port, its baud rate and its GPS port, for the emulator.

### qFT8 page

qFT8 is not in this repository, not installed by `make card-install`, and never downloaded by the card by itself. This page installs it, on a network with internet (the card's own network has none: join one on the Wi-Fi page first).

- **qFT8 on this card:** the version installed (or "not installed"), the latest release on qFT8's own release page with when it was looked up, and the version this card was tested with (`deploy/qft8.version`). The page looks the latest release up when it is opened and its answer is more than 15 minutes old (a minute, when the last lookup failed); "Check again" looks now.
- **Install**, or **Update to <version>** when a newer release is out, downloads the latest release, checks it, installs it, and runs the bridge once so that qFT8 unpacks itself (and, on a first install, makes its password). An update asks first. A bridge that is running is off for the whole install or update, a few minutes, and is started again afterwards, also when it fails; one that is off stays off; the password stays the same. Until it is done the bridge cannot be switched on from the Main page. "Downloading qFT8…", "Checking the download…" and "Installing qFT8…" are shown while it runs, and the page refreshes itself. A failure is shown with its reason, and a failed update leaves the card on the version it had.
- **The check:** the tested version is checked against the SHA-256 in `deploy/qft8.sha256`; any other against the checksum list of its own release, which is fetched first, before the bridge is stopped. That list catches a damaged download, but not a release that was changed at its source. When the latest release is newer than the tested version, the page says so.
- **Go back to <version>:** the card keeps the version an update replaced, and nothing older; the older ones are removed once the bridge is stopped, never while it runs. This button returns to it (asked first; the bridge is stopped for about a minute). Nothing is removed by it.
- **Remove qFT8:** shown when anything of qFT8 is on the card (also a qFT8 whose install never finished), below the other buttons, and asked first. It switches the bridge off (standby), ends any qFT8 still running outside the bridge, and deletes qFT8 from the card. It runs in the background: the page says "Removing qFT8…" with a busy bar until it is done, then "not installed" and Install. The bridge password and the settings are kept, so installing it again needs nothing new on the clients. If it fails, the page says "Removing qFT8 failed: <why>".
- **While qFT8 is downloaded, installed or removed** the page says which ("Downloading qFT8 <version>…", "Checking the download…", "Installing qFT8…", "Removing qFT8…"), shows a bar under it, and looks again every 3 seconds. While downloading the bar shows how far, for example "42 of 101 MB" (or "42 MB so far" when the release page did not say the size); otherwise it only shows that the card is busy.
- **Finish installing:** if the power went during an install's or update's last step, the run of the bridge in which qFT8 unpacks itself, the page says "qFT8 <version> has not finished installing." and offers this button instead (not asked first). It does that run alone, with a bridge that is running stopped for it and started again; nothing is downloaded and no internet is needed, whatever the latest version is. Until then the bridge cannot unpack itself on the read-only card and keeps restarting.

`make bridge-install` still installs the tested version by hand from the Mac (section "qFT8 bridge").

### The reset file

A file named `link705-reset` on the card's boot partition, the partition any computer shows when the card is in its reader (`/boot/firmware` on the running card). What is in it does not matter. At the next boot the card skips its saved networks: its own network goes back to `Link-705` with `abcdefgh` and comes up at once, the Wi-Fi page's switch goes back to Access Point, and the file is removed. The saved networks are kept. If the shipped network cannot be written, the file is kept and the next boot tries again.

Use it when the card cannot be reached otherwise: the card's own password was changed and forgotten with no saved network in range, or the card joined a network on which the client cannot reach it. It has not yet been tried on a card (design acceptance step 7).

## 6. The read-only card

From the first reboot after `make card-install`, the card's two partitions, `/` and `/boot/firmware`, are mounted read-only, like DigiPi's. The installer keeps the original file table as `/etc/fstab.link705-orig`.

- Held in memory, and empty after every reboot: `/tmp`, `/var/tmp`, `/var/log` and `/var/lib/NetworkManager`.
- `/etc/resolv.conf` is a link to NetworkManager's copy in `/run` (the original is kept as `/etc/resolv.conf.link705-orig`).
- Swap is in memory only; the swap file `/var/swap` is removed.
- The system's periodic jobs that write to the card are switched off (the list is `deploy/readonly-units.conf`), and so is cloud-init, which Imager uses for the first boot only.

The pages and the `make` targets (`card-install`, `deploy`, `bridge-install`, `use-bridge`, `use-link705d`) make the card writable when they need to write and read-only again afterwards, by themselves. Nothing has to be done by hand for them.

To change a file by hand:

```
sudo remount        # The SD card is writable until the next reboot.
sudo remount ro     # The SD card is read-only.
```

Both also open and close `/boot/firmware`. `sudo remount ro` is refused while a page or a `make` target is writing ("remount: card in use by a helper; try again in a moment"); try again a moment later. A reboot makes the card read-only again in any case. While the card is writable through `sudo remount`, the pages leave it writable.

NetworkManager cannot write on the read-only card, not even while the card is writable for a helper, because it runs with a view of the file system of its own. So `nmcli connection modify` and `nmcli connection delete` fail. The pages write and remove the network files themselves, and NetworkManager only reads them.

## Bench warning: dummy load first

Opening a serial port on Linux briefly pulses the RTS and DTR lines, and some CAT interfaces key the transmitter from those lines. **The radio must be on a dummy load before the first `make probe`.**

`benchprobe` never transmits on purpose, except `benchprobe ptt -allow-tx`, which a person must run explicitly. Holding DTR or RTS high (`-dtr=true`, `-rts=true`) may also key the radio while a port is open, so those flags are refused unless `-allow-tx` is given too.

## Bench session

Everything below runs from the Mac, in the repository, with the card set up by `make card-install` (section 4). Nothing here changes a menu setting on the radio, and nothing in it should: leave the TX-500MP's menus exactly as they are.

### Wiring

- [ ] Pi: the LiNK500MP's USB cable goes through a micro-USB OTG adapter into the Pi's inner micro-USB port, the one marked "USB". Power goes into the outer port, marked "PWR".
- [ ] TX-500MP: on a dummy load, at minimum power, left in its current TS-2000 CAT mode.
- [ ] GPS antenna: placed with a view of the sky.

### First probe

```
make probe
```

- [ ] Watch the radio's TX indicator for the whole run, and write down whether it flickers. Linux briefly raises DTR and RTS each time a serial port is opened, and `benchprobe all` opens each port at most twice; a flicker means the box keys the radio from one of those lines.
- [ ] Identification writes `ID;` and `FA;` to every serial port that is not a GPS, including any TNC or other serial port the LiNK500MP may have. Nothing else is written, and never `TX;`.
- [ ] Open `bench/<YYYYMMDD-HHMM>/report.md`. Under "Serial ports" it names the CAT port and the GPS port (with the device each one resolves to), and states the DTR/RTS levels used.

### When every port is `unknown`

Some USB serial devices send nothing until DTR is raised. A raised DTR line can key the radio for as long as a port is open, so benchprobe refuses `-dtr=true` without `-allow-tx` (on `ports`, `cat`, `gps` and `all` that flag only permits the raised line; they still never send `TX;`). The radio must be on the dummy load, at minimum power; watch its TX indicator, and press Ctrl-C if it transmits:

```
make probe PROBE_ARGS='-dtr=true -allow-tx'
```

- [ ] If the report has a warning about by-path names, two identical USB serial adapters share one `/dev/serial/by-id` name. The tool then probes the hidden one by its `/dev/serial/by-path` name, and `cat_device` and `gps_device` in the config must use by-path names too.
- [ ] Compare by hand with `picocom` (installed by `make card-install`; it raises DTR and RTS when it opens the port): `ssh -t pi@<bridge-name>.local picocom -b 9600 --echo /dev/serial/by-id/<name>`, type `ID;`, and look for a reply such as `ID019;`. Leave picocom with Ctrl-A Ctrl-X.

### Transmit test

Only with the dummy load connected and the power at minimum. Use the CAT port from the report, so no port is probed again:

```
ssh -t pi@<bridge-name>.local benchprobe ptt -port /dev/serial/by-id/<cat-port> -allow-tx -seconds 1
```

- [ ] The tool keys only if the port answers `ID;` or `IF;` and the radio is not already transmitting. Afterwards it asks `IF;` and expects "radio reports receive".
- [ ] If it prints that the radio STILL REPORTS TRANSMIT, or that receive could not be confirmed, look at the radio at once and, if it is transmitting, press its own PTT or switch it off.
- [ ] Ctrl-C (or a dropped SSH session) stops keying and sends `RX;`.

### Mode numbers

The TS-2000 mode digits the TX-500MP reports have to be read off the radio, one mode at a time:

1. Select a mode on the radio's front panel (LSB, USB, FM, AM, DIG). **Do not select CW or CW-R:** with this setup connected the radio transmits continuously in those modes (see `docs/bench-results.md`). If it has to be done, only on a dummy load at the lowest power setting.
2. Run `ssh pi@<bridge-name>.local benchprobe cat -port /dev/serial/by-id/<cat-port>`.
3. Write down the `MD;` line next to the mode name.

Repeat for every mode, then put the radio back in the mode it started in.

## qFT8 bridge

qFT8 on the client controls the radio through qFT8's own bridge running on the Pi. The bridge is qFT8's Linux build started with `--bridge`: it has no window, does no decoding, and passes CAT bytes and audio between the radio and the client. The design is in `docs/2026-11-29-qft8-bridge-design.md`; what was measured is in `docs/bench-results.md` under "qFT8 bridge".

### Install (once, and again for a new qFT8 version)

`make card-install` sets up everything the bridge needs except qFT8 itself: the `qft8` user, the service and its settings file, and `benchprobe` (which sends `RX;` to a radio the card looks after). qFT8 is then installed from the qFT8 page (section 5). No sound server is needed: the bridge opens the sound card directly. To install qFT8 by hand from the Mac:

```
make bridge-install       # download the pinned build, check it, install it under /opt/qft8/ on the Pi
make use-bridge           # start the bridge (and restart it after installing a new version)
```

- **The bridge needs no radio settings.** It passes every radio that is plugged in through to the client; qFT8 on the client chooses the radio type, port, baud rate and sound device. A fresh card's `/etc/link705/qft8-bridge.env` has the radio keys empty, and then nothing is sent to any radio by the card.
- **Before every start** the bridge's service puts the card's default sound levels in force on every USB sound device whose levels were not saved on the Sound page (see "Sound page"), and says each change in the bridge's log (`make bridge-logs`), for example "bridge-levels: sound card 0 (Device), control Mic: capture set to 100 %". The same is done when a USB sound device is plugged in and at every boot. A fresh card's LiNK500MP sound chip comes up with its receive level at 0 % and a transmit level at which the TX-500MP gives 0 W.
- **The bridge refuses to start** without its settings file or qFT8, and, on a card whose settings name a return-to-receive command, while `QFT8_CAT_DEVICE` or `QFT8_CAT_BAUD` is empty or `benchprobe` is not installed; it says which.

#### The radio the card looks after (by hand, for a TX-500MP)

A fresh card returns no radio to receive if the bridge program itself dies in mid-transmission: what remains is qFT8's own fail-safe when a client's session breaks, and its longest-transmission limit of 600 seconds. A card that is used with one TX-500MP and its LiNK500MP can be given the old protection, and its sound levels, by hand. Find the radio's CAT port first (`make probe`, the radio on a dummy load, section "First probe"). On the Pi, `sudo remount`, then `sudo nano /etc/link705/qft8-bridge.env`, fill in these keys (the port is the radio's own, from `make probe`), save, and `sudo remount ro`. Then restart the bridge: `make use-bridge` from the Mac, or switch the bridge off and on again on the Main page.

```
QFT8_CAT_DEVICE=/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_...-if00-port0
QFT8_CAT_BAUD=9600
QFT8_RX_COMMAND=RX;
QFT8_SOUND_CARD=Device
QFT8_LEVEL_CONTROL=Speaker
QFT8_CAPTURE_CONTROL=Mic
QFT8_SPEAKER_LEVEL=100%
QFT8_CAPTURE_LEVEL=100%
```

From then on the card sends `RX;` to that port before every start of the bridge and after every stop, sets the transmit and receive levels at every start, and refuses to start the bridge without that port, the baud rate or `benchprobe`. The `RX;` after a stop is sent once every process of the bridge has gone: the bridge's launcher gives qFT8 10 seconds to end, then kills it, so the port is free by then; while the port is still busy being closed, the card tries again for up to 5 seconds. When the bridge is switched off and not started again (Off on the Main page, the IC-705 emulator, a factory reset, Remove qFT8), the card sends `RX;` once more after the stop has finished. `make card-install` keeps the file as it is. A card set up before 2026-12-01 has these values already if its settings file names the radio's port; if it names the port but lacks some of these keys, the next `make card-install` adds them with the values above (and says so). A card whose file names no port has no return to receive until the keys are filled in by hand.

- The download is kept in `downloads/` on the Mac and checked against `deploy/qft8.sha256`. For a new tested version, change `deploy/qft8.version` and add the new file's line to `deploy/qft8.sha256`. The qFT8 page's Update takes the latest release whatever these say.
- `make bridge-install` has not yet been tried on a read-only card.
- The bridge runs as the user `qft8` (home `/var/lib/qft8`). qFT8 unpacks itself there on first start, about 190 MB.

### Choose who holds the radio

The bridge and `link705d` both need the radio's CAT port and sound card, so only one runs. Starting either stops the other. The switches on the Main page do this; so do these targets:

```
make use-bridge           # the bridge runs now and at every boot
make use-link705d         # link705d runs now and at every boot
make bridge-logs          # follow the bridge's log
```

`make use-bridge` restarts a bridge that is already running. Use it after changing the settings file.

On a card whose settings name a radio (above), whenever the bridge stops, and again before it starts, the Pi sends `RX;` to that radio; on a fresh card it sends nothing. After any exit the bridge restarts by itself after two seconds; only switching it off (on the Main page, or `make use-link705d`), or `systemctl stop`, keeps it down.

### Password

The bridge's password is on the Main page, behind "Show", where it can also be changed (section 5). Type it into qFT8 once. Do not put it in this repository.

qFT8 makes its own password (8 characters) at its first run, which the install from the qFT8 page does, and keeps it in `/var/lib/qft8/.qft8-bridge/password`; an update keeps it. A password of one's own, set on the Main page, is kept by the card in `/etc/link705/bridge-password.env` (root only) and is the one in force while that file is there. `make bridge-password` prints the password in force, as "Show" on the Main page does.

qFT8's own `--show-password` is not used: it insists on `--tx-volume`, and after printing the password it goes on to start a bridge, which fails while the service holds the port.

### Client settings

Found to work on 2026-11-29 with qFT8 on an Android phone. The iPhone and macOS apps connect with the same settings; the iPhone app's audio did not keep up in 3.39, see `docs/bench-results.md`, "qFT8 on the iPhone, after the power cycle".

- [ ] Client on the same network as the Pi: the home Wi-Fi, or the card's own network `Link-705`.

The card does not choose a radio: everything below is chosen in qFT8 on the client. These are the settings for a TX-500MP with a LiNK500MP, and the Main page no longer shows them. **Two of them protect the radio: read them first.**

- [ ] **On the radio: select DIG by hand.** qFT8 never selects a mode with the TX-500 type, so the radio stays in DIG across band changes, and stays in whatever else it was left in.
- [ ] **Never select a CW mode in qFT8.** With this setup the radio transmits continuously in CW and CW-R.
- [ ] qFT8: Settings, DEVICE CONFIGURATION, Radio connection: "qFT8 bridge". Pick the bridge by its name (`Link-705` on a fresh card; `TX-500MP` on a card set up before 2026-12-01) and enter the password.
- [ ] Radio type: **TX-500**. The app has no TX-500MP entry, and TX-500 works with the radio left in its Kenwood TS-2000 CAT mode. Do **not** use "Kenwood TS-2000": it sends `MD2;` with every frequency change, which takes the radio out of DIG.
- [ ] Radio port on the bridge: choose the CAT port by hand, never AUTO. It is the entry containing `709d3b5f`. The other two are the GPS and the LiNK500MP's TNC.
- [ ] Speed 9600. Keying by CAT.
- [ ] Sound device on the bridge, receive and transmit: the entry named `Device`, for example `Device [plughw:0,0]`. The number changes between boots. `alsa_playback.java [default]` is not the one. With no sound server (since 2026-12-01) the bridge lists both `Device [default]` and `Device [plughw:0,0]`; on the spare card the client used `Device [default]`, and qFT8 warns that it cannot set the transmit level of that one.
- [ ] Check again that the radio is in DIG, and that no CW mode is selected in qFT8.

Things to know:

- qFT8 sets the radio's clock to UTC when it connects, and again every few minutes.
- qFT8's option to stop transmitting on high SWR probably cut two transmissions short on the dummy load.
- The transmit audio level on the LiNK500MP is the sound card's Speaker level on the Pi, not what qFT8 asks for. Until it is saved on the Sound page it is the card's default, 100 %; once saved, it is kept across reboots. On a card whose settings still name the sound card (above), the bridge sets `QFT8_SPEAKER_LEVEL` (100 %) at every start instead, until the first Save on the Sound page empties those keys.
- The receive audio level is the sound card's `Mic` capture control. A card on which it was never set starts at 0 % and receives nothing: on the spare card the client connected and CAT worked, but there was no audio. The card's defaults set it to 100 % (with its switch on) when the device is found and before every start of the bridge, until levels are saved on the Sound page; on a card whose settings name it the bridge sets `QFT8_CAPTURE_LEVEL` instead. The Sound page shows it (the `Mic` row's level, "from the radio (receive)"; 100 with its box on on the spare card) and sets it. On the spare card, after the level was changed by hand, the client had to disconnect from the bridge and connect again before it received.
- If the bridge dies while the radio is transmitting, on a card whose settings name the radio the Pi sends `RX;` within about two and a half seconds; on a fresh card nothing does, and qFT8's own fail-safe and its 600-second limit are what remain. If the Pi itself loses power while the radio is keyed, nothing sends it: use the radio's PTT or power switch.

### Watching what qFT8 sends

```
make bridge-cat           # every CAT command qFT8 writes, and every reply, live; Ctrl-C to stop
```

It writes nothing to the port, but it does slow the bridge: it runs `strace` on it, which pauses the bridge briefly at every read and write. Use it on the dummy load to see what is sent, and do not leave it running on the air. It needs the bridge running and the LiNK500MP plugged in. It watches the port named in `QFT8_CAT_DEVICE`, so on a card whose settings name no radio it stops with "watch-cat: QFT8_CAT_DEVICE is empty": give it the port first, in `/etc/link705/qft8-bridge.env` (`sudo remount`, set `QFT8_CAT_DEVICE=` to the radio's `/dev/serial/by-id/...` port from `make probe`, `sudo remount ro`). A port without `QFT8_RX_COMMAND` sends the radio nothing; it is only used by the watcher.

## Config fields

`/etc/link705/config.json` (template: `deploy/config.example.json`). Unknown fields are rejected, so a typo stops the daemon at start. Save on the Initialize page writes `radio_model`, `cat_device`, `cat_baud`, `gps_device` and `audio_device`; the installer makes the file once and never changes it.

| Field | Meaning | Default / example |
| --- | --- | --- |
| `cat_device` | Serial device for the TX-500MP CAT port (TS-2000 mode) | empty; set by Save on the Initialize page |
| `cat_baud` | CAT baud rate (8N1) | 9600 |
| `gps_device` | Serial device that delivers NMEA from the GPS | empty; set by Save on the Initialize page (empty for none) once the emulator is built; until then Save keeps it |
| `audio_device` | ALSA device of the radio's sound card | empty; set by Save on the Initialize page, from the radio's model file |
| `username` | Login the Icom LAN client must present | placeholder; change it |
| `password` | Password the Icom LAN client must present | placeholder; change it |
| `control_port` | Icom LAN control port | 50001 |
| `civ_port` | Icom LAN CI-V port | 50002 |
| `audio_port` | Icom LAN audio port | 50003 |
| `allow_tx` | Allow the daemon to transmit | `false`; leave it off until you mean it |
| `radio_model` | Which radio model file the card uses: a file in `deploy/radios/`, installed in `/usr/local/share/link705/radios/`. Set by Save on the Initialize page. | `tx500mp` |

On the read-only card, edit between `sudo remount` and `sudo remount ro`. After editing, `sudo systemctl restart link705d` on the Pi (or `make deploy`). The log shows `transmit disabled` or `TRANSMIT ENABLED`.

The qFT8 bridge has its own settings file, `/etc/link705/qft8-bridge.env` (template: `deploy/qft8-bridge.env.example`). The installer creates it once, adds any key a newer template has, and never changes a value that is set. A settings file that was already on the card and names a radio port (`QFT8_CAT_DEVICE`, or `cat_device` in `config.json`) gains any radio key it lacks with the TX-500MP's former value (`QFT8_CAT_BAUD=9600`, `QFT8_RX_COMMAND=RX;`, `QFT8_SOUND_CARD=Device`, `QFT8_LEVEL_CONTROL=Speaker`, `QFT8_CAPTURE_CONTROL=Mic`, `QFT8_SPEAKER_LEVEL=100%`, `QFT8_CAPTURE_LEVEL=100%`), so a card that names a port keeps or gains the return to receive; a key that is there, even empty, is kept. A file that names no port, and a fresh card's, gets them empty. On a fresh card the eight radio keys below are empty, and the bridge needs none of them; filling them in makes the card look after one radio (see "The radio the card looks after"). With the emulator built, Save on the Initialize page writes the radio's keys, from the radio's model file: `QFT8_CAT_DEVICE`, `QFT8_CAT_BAUD`, `QFT8_RX_COMMAND`, `QFT8_SOUND_CARD`, `QFT8_LEVEL_CONTROL` and `QFT8_CAPTURE_CONTROL` every time, and `QFT8_CAPTURE_LEVEL` only when the file has none.

| Field | Meaning | On a fresh card / for a TX-500MP |
| --- | --- | --- |
| `QFT8_TX_VOLUME` | Required by qFT8, 1 to 100: the level qFT8 tries to set for transmitting. On the LiNK500MP's sound card it has no effect: qFT8 reports that the level it sets "reads 100 %", and the real transmit level is the sound card's Speaker control (see "Client settings"). Set on the Sound page, which restarts a running bridge. | `100` (since 2026-12-02; qFT8's own usual level is 70); cards set up earlier keep theirs: `70`, or `10` |
| `QFT8_BRIDGE_NAME` | Name qFT8 sees when it looks for bridges. Empty or missing: the card's own name, `link705` (the same on every card, so the card answers at `link705.local`). Set on the Main page (empty there: the card's own name again), which restarts a running bridge. The installer never adds or changes this key on a card that has one; a factory reset empties it. | empty (the card's own name, `link705`); cards set up earlier keep theirs: `TX-500MP`, or `Link-705` on a card installed from this branch before 2026-12-01 |
| `QFT8_RX_COMMAND` | The command that returns the radio to receive. When it is filled in, it is sent to `QFT8_CAT_DEVICE` when the bridge stops and before it starts, and the bridge will not start without the port, the baud rate or `benchprobe`. Empty: nothing is sent to any radio. | empty / `RX;` |
| `QFT8_CAT_DEVICE` | The radio's CAT serial port, for the RX command, and for `make bridge-cat`. Ignored without an RX command. | empty / the radio's `/dev/serial/by-id/...` port (the installer also fills it from `cat_device` in `config.json` while it is empty) |
| `QFT8_CAT_BAUD` | CAT baud rate, for the RX command. Ignored without one. | empty / `9600` |
| `QFT8_SOUND_CARD` | ALSA name of the radio's sound card. Empty: no level is set from this file. | empty / `Device` |
| `QFT8_LEVEL_CONTROL` | The sound card's transmit level control (see `QFT8_SPEAKER_LEVEL`) | empty / `Speaker` |
| `QFT8_SPEAKER_LEVEL` | Transmit audio level: set on the level control at every bridge start, when the card and the control are named too. | empty / `100%` |
| `QFT8_CAPTURE_CONTROL` | The sound card's capture control (see `QFT8_CAPTURE_LEVEL`) | empty / `Mic` |
| `QFT8_CAPTURE_LEVEL` | Receive audio level: set on the capture control at every bridge start, when the card and the control are named too. (The sound card `QFT8_SOUND_CARD` names, when `QFT8_LEVEL_CONTROL` is filled too, counts as saved: the card's default levels leave it alone, but for its monitor, which is kept off. Any other USB sound device not saved on the Sound page gets them.) | empty / `100%` |

A Save on the Sound page empties `QFT8_SOUND_CARD`, `QFT8_LEVEL_CONTROL`, `QFT8_CAPTURE_CONTROL`, `QFT8_SPEAKER_LEVEL` and `QFT8_CAPTURE_LEVEL` when any of them is filled in, once its levels are kept, so that the bridge no longer sets its own levels over the page's; it leaves every other line as it was. Save on the Initialize page (with the emulator built) fills the first three in again; with the two levels empty, the bridge still sets none.

Edit it between `sudo remount` and `sudo remount ro`, then `make use-bridge`.

A password of one's own for the bridge is not in this file: the Main page keeps it in `/etc/link705/bridge-password.env` (root only, one line `QFT8_BRIDGE_PASSWORD=...`), which the bridge's service reads too.
