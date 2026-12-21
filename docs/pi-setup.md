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
- After a re-flash or a factory reset the Pi has a new host identity and `ssh` warns that the host changed. Clear the old entry with `ssh-keygen -R <bridge-name>.local` (and `ssh-keygen -R link705.local` for a card set up before the address followed the bridge's name).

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
- installs the packages it needs (among them `gpsd`, `chrony` and `pps-tools` for the GPS and the time server) and makes the users `link705`, `qft8` (the bridge) and `link705web` (the pages); `pi` joins the `dialout` and `audio` groups;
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

The card has four web pages, Main, Wi-Fi, Sound and qFT8, for a phone or a computer on the same network as the card. There is no login: anyone on that network can use them. A Tailscale page joins them while the Tailscale switch on the Main page is on (section "Tailscale page"), and an SSH page, the last tab, on a card flashed from the image and on any card that has joined Tailscale (section "SSH page"). A TCI page joins them while TCI is on or has failed (section "TCI page"), and the qFT8 page is hidden while the bridge is off and qFT8 is installed (it shows while the bridge is on or has failed, while qFT8 is not installed and while a download is busy). Another, Initialize, chooses the one radio the IC-705 emulator talks to; it is hidden with the emulator until the emulator is built, and its address answers "This page comes back with the IC-705 emulator.".

- **On the home network:** `http://<bridge name>.local` (the bridge's name with `.local`, shown on the Main page; a fresh card's is `link705`), or the card's IP address on that network.
- **On the card's own network:** `http://10.42.0.1`, or `http://<bridge name>.local`.

The card's address follows the bridge's name: changing the name on the Main page changes it at once (nothing is written for it, and the system's own host name is not changed). A host name set in Raspberry Pi Imager or with the image build's `--hostname` does not change the address either: after installation the card answers at `link705.local`, or at `<bridge name>.local` once the bridge has a name; that host name is only the name the card gives the router. If two cards on one network have the same name, the second answers at `<name>-2.local`; the Main page shows the address that really works. The pages answer only under the card's own names: that address and its IP addresses (the system's `link705.local` only while avahi gives no name, since the card then no longer answers it). Once the card has joined Tailscale, its Tailscale address and its Tailscale names (the short name and the full `<name>.<network>.ts.net`) are among them. Under any other name they refuse and list the names to use. The pages carry the card's mark, a suspension bridge, as the title's picture and the tab icon; adding a page to a phone's home screen uses it as the icon.

### The card's own network

The switch on the Wi-Fi page decides what the card is at every boot (it is kept in `/etc/link705/wifi-mode`):

- **Access Point**, as shipped: the card is a network of its own at once, whatever networks it has saved. A network set in Raspberry Pi Imager is saved but not joined until the switch is on Wi-Fi Client.
- **Wi-Fi Client:** the card joins one of the Wi-Fi networks it has saved. If it has none, or has joined none of them after 60 seconds, it becomes a network of its own instead, until the next boot; the switch stays on Wi-Fi Client.

A card that has no setting of the switch yet and is on a saved Wi-Fi network while the installer runs (`make card-install`, `install.sh`) is set to Wi-Fi Client by the installer, so it stays on that network: a card brought up to date from a version without the switch, or a stock card set up over its Wi-Fi. The installer says so ("the Wi-Fi page's switch was set to Wi-Fi Client"). A card made from the image, and one that is on its own network, on a wired one only or on none during the run, is an Access Point.

The card's own network:

- name `Link-705`, password `abcdefgh` as shipped (WPA2, channel 6); the card is at `10.42.0.1` and gives the client an address;
- no internet on it; qFT8 on the client still works the bridge over it.

The shipped password is public: anyone who has the image knows it. The Wi-Fi page says so and asks for it to be changed. The card stays on the network it chose until the next boot.

Every page ends with a strip showing the card's version, the owner's callsign and the year, for example `ver 1.1 AC8L ©2026`; the version is the repository's `VERSION` file, installed as `/usr/local/share/link705/version`.

### Main page

- The line under the title says which network the card is on, and whether the card is read-only.
- **qFT8 Bridge** ("for qFT8 on a phone, tablet or computer"), with a status edge (green on, grey-blue off, red failed), a switch, and its state in words under the name: **Bridge is On** (green), **Bridge is Off** (followed by "· switch it on to use the radio from qFT8" when the switch can be used), or **Bridge has failed** (red). The line under the title on every page says the same words between the network and the SD card (for example `on "HomeWiFi" · Bridge is Off · SD card is read-only`). "Only one holds the radio: switching the bridge or TCI on switches the other off. Both off = standby. The choice is kept across reboots." A bridge that has failed is red, with its reason, and offers "Switch off" and "Try again". The IC-705 emulator's row is hidden until the emulator is built.
- The bridge's switch is greyed out while qFT8 is not installed ("install it on the qFT8 page"; "qFT8 is being installed" or "qFT8 is being removed" while it is), and for nothing else.
- **TCI Server** ("for JTDX, WSJT-X Improved, MSHV and other TCI programs"), a row under the bridge's, with the same edge, switch and words: **TCI is On**, **TCI is Off** (followed by "· switch it on to use the radio from a TCI program"), **TCI has failed** with its reason. The switch is never held back for want of a radio. While a radio is served, the row's radio line is "<name> · <place> · in the program, TCI server <address>" (for example "QRP Labs QMX+ · USB · in the program, TCI server tx-500mp.local:40001"); with none, while the TCI tab is shown, it says "no radio found · see the TCI tab" (a link). Switching TCI on switches the bridge off, and switching the bridge on switches TCI off (`set-mode tci`, and the units' `Conflicts=`). The line under the title says "TCI is On" while it runs. See section "TCI server" below.
- **Tailscale** ("operate your radio from internet"), a row under the bridge's, with its own switch. **Tailscale is Off** is the default and is what a card has without Tailscale. Switched on, it says **Tailscale is On** and what is missing or how it stands, after a dot: "not installed" (then "install it on the Tailscale page"), "being installed", "not joined" ("join a Tailscale network on the Tailscale page"), "joined, waiting for its address", "connected" (Tailscale is in force but the bridge does not listen on its address: the qFT8 is older than 3.45), "bridge listens on Tailscale only" (the dot is green while Tailscale is in force), "stopped: the card is its own network" or "sign-in no longer valid". The line "operate your radio from internet" stands under the name in every state. The row does not say how to connect: the box "Enter in qFT8 on the client" does, and it alone. While that box's Address row shows the card's full name in Tailscale (for example `link705.example.ts.net`: the bridge's name, then the network's name), the row adds nothing. While it does not (the switch off, or no connection through Tailscale), a card that has joined says under the switch which network it is in, so that a join that was not the owner's is seen: "in the Tailscale network <network>" with the network's name alone. That name is the network's own DNS name as Tailscale gives it (its MagicDNS name, such as `example.ts.net`), never the account's e-mail address, for the pages have no login; when neither is known, the line says "in a Tailscale network" [to be confirmed on the bench]. Switching on downloads nothing; switching off stops Tailscale and puts the bridge back on the Wi-Fi, without a reboot, and keeps the program and the sign-in. On a card that has joined, switching off asks first: "Switching Tailscale off ends every connection through Tailscale, this one included if you came that way. It can be switched on again only from the card's own Wi-Fi. SSH is stopped until Tailscale is switched on again.", with the buttons **Switch Tailscale off** and **Cancel**. Switching on never asks. The Tailscale page is described below. A real card has shown "Tailscale is Off", "not installed", "joined, waiting for its address" and "bridge listens on Tailscale only"; which of the other words it shows, and when, is [to be confirmed on the bench].
- **Updates** ("update the card from the Link705 release page"), the last row, under GPS and the Time server, with its own switch. **Updates are Off** is the default, as on a fresh card or after a factory reset. Switched on, it says **Updates are On**, with "· <version> is available" when a newer release with an update file is out, or "· updating" while an update runs, and "see the Update page." with a link. While it is on, the **Update** tab is shown and the version at the foot of every page links to it; while it is off, the tab and the link are gone, the tab's addresses lead to the Main page (an Update page left open through an update that ends with updates off lands there, not on an error), and the card looks nothing up. Switching off is refused while an update runs or one was cut short. See section "Update page" below.
- **SSH** has a page of its own (section "SSH page"). One line of it stays on the Main page, above the Reboot row: on a card from an image up to 1.0-Beta2 whose login still has that image's public password, with SSH on, "The login pi still has the public password of the image this card was made from (raspberry). Make one of this card's own on the SSH page.", with a link to the SSH page [to be confirmed on the bench].
- **Enter in qFT8 on the client:** the **Address** (the bridge's name with `.local`, as avahi answers it, and the card's IP address on its network, for example `tx-500mp.local or 192.168.1.5`), the **Password** (behind "Show") and the **Bridge name**, then "qFT8 finds the bridge by its name on the same network. If it does not, type the address by hand. Then the password. In qFT8, choose your radio's type, its port and its sound device. The card passes every radio that is plugged in through to the client. Sound levels are on the Sound page." What to choose for a TX-500MP is under "Client settings" below, with its warning: never select a CW mode. While Tailscale is in force, the Address is the card's way in through Tailscale: its full name in Tailscale and its Tailscale address, for example `link705.example.ts.net or 100.101.102.103` (the address alone while Tailscale gives no name), with the note "qFT8 does not find the bridge by itself through Tailscale: type this name or address. The device with qFT8 must be in the same Tailscale network." This holds whether the bridge is on or off. While the bridge runs and does not listen on Tailscale (a qFT8 older than 3.45), a row **On the Wi-Fi** under the note gives the address of before (`tx-500mp.local or 192.168.1.5`). The sentence under the settings then begins "Enter the password." while the Address gives the Tailscale way in and there is no **On the Wi-Fi** row; with that row it is the sentence of before. A real card has shown the Address with the Tailscale name while the bridge ran on Tailscale; the Address with the bridge off, the row **On the Wi-Fi** and that sentence are [to be confirmed on the bench].
- **The bridge's password:** "Show" shows it. "New password" asks first, then qFT8 makes a new one and the old one stops working: every client has to be given the new one. "Set password" takes a password of one's own: "8 to 64 characters: letters, digits and - _ . + = @ % : , / ! ? * ^ ~". qFT8 does not keep a password it is given, so the card keeps it (in `/etc/link705/bridge-password.env`, readable by root only) and gives it to qFT8 at every start; "New password" forgets it. For either, the bridge is stopped and started again if it was running. "New password" and "Set password" stay disabled until qFT8 is installed.
- **The bridge's name:** "Bridge name" under the password forms, filled with the name set, or empty with the card's own name (`link705`, the same on every card) shown in grey; "Set name" saves it: "1 to 32 letters, digits or -. Leave it empty for the card's own name (...). The bridge restarts, and in qFT8 the bridge is then found under its new name." (While Tailscale is in force: "The bridge restarts. The card's name in Tailscale changes with it."; with the **On the Wi-Fi** row: "The bridge restarts, and in qFT8 on the Wi-Fi the bridge is then found under its new name. The card's name changes with it, in Tailscale and on the Wi-Fi (<name>.local)." On a real card the new name reached `<name>.local` and Tailscale's own record of the card within seconds, but the card's full name in Tailscale stayed the old one, and the pages show the name Tailscale gives. Tailscale's console may be set not to follow the card's name (in the machine's "Edit machine name", "Auto-generate from OS hostname"); a new name can always be given there.) The first and the last character must be a letter or a digit (what a host name allows); a name set earlier that does not fit stays as it is until a new one is set. Saving restarts a running bridge (its stop returns the radio to receive); one that is off stays off. No question is asked first, and the form is there whether or not qFT8 is installed. It is refused, with the card unchanged, while qFT8 is being installed or removed. Every card starts as `link705`: with two cards on one network, give each its own name on the Main page (until then the second one's address is what its Main page shows, for example `link705-2.local`).
- **Reboot** and **Shut down**, each asked first. After a shutdown the card stays off until its power is unplugged and plugged in again.
- **Factory reset** (in red, beside them) puts the card back as a fresh install leaves it, without reflashing the SD card, and restarts it as its own network "Link-705" with the password "abcdefgh". Its own page asks first: type RESET (in capital letters) and press "Reset the card". The answer comes before the card restarts; join "Link-705" about a minute later and open http://10.42.0.1. It cannot be undone.
  - It removes: qFT8 and its bridge password; a password of one's own; the radio check; the stored sound levels; every saved Wi-Fi network, whatever its file is called (in `/etc/NetworkManager/system-connections`, all but the card's own network); every netplan file that holds a Wi-Fi network (the one set in Raspberry Pi Imager among them); Imager's `/boot/firmware/network-config` and every file cloud-init wrote at the first boot (under `/var/lib/cloud/instances/*/` and `/var/lib/cloud/data/`, at any depth; the directories stay), which hold that network's password among Imager's settings, as long as cloud-init is switched off (`/etc/cloud/cloud-init.disabled`, there on every card from the image and from the installer; without it they are left and the reset counts a failed step); half-written copies of the settings files left by a power cut; in qFT8's home (`/var/lib/qft8`) everything but the files `/etc/skel` gives a new home, and `/opt/qft8` once it is empty; and what the first boot left on the SD card itself under the in-memory `/var/log` and `/var/lib/NetworkManager`, which a removal on the running card never reaches: the logs from before the card became read-only, every file of them (cloud-init's, where `cloud-init.log` holds the network set in Imager, with its password, and the login's password hash; the journal; the login records `wtmp`, `btmp` and `lastlog`, which hold the addresses the card was logged into from; dpkg's and apt's), and NetworkManager's state (leases, the networks seen), all but `NetworkManager-intern.conf`. The bridge's settings, `config.json` and the TCI server's settings (`tci.env`: no radio chosen, no pin) are put back as shipped, the radios TCI found (`/var/lib/link705/tci-found.json`) are removed, and the list of sound devices saved on the Sound page (`/etc/link705/sound-saved`) is emptied: every USB sound device gets the card's default levels again.
  - A card installed before this version still holds its first boot's logs, cloud-init's with the Wi-Fi password given in Imager, until it is brought up to date: the installer run again, or a factory reset with this version.
  - It signs the card out of Tailscale and removes everything of it: see "Tailscale page", "Leaving Tailscale".
  - On a card flashed from the image it leaves the login as a fresh flash does: SSH off, the login's processes ended, its password removed (no hash is kept behind a lock, and the copy in `/etc/shadow-` is overwritten), its home emptied and filled again from `/etc/skel` (keys in `authorized_keys`, the shell history and every file left there go), root's `/root/.ssh` and `/root/.bash_history` removed, and the sudo rules added by hand removed (every file in `/etc/sudoers.d` that the image's first boot did not record in `/etc/link705/sudoers-shipped` and that is not the card's own `link705-*`; a card whose image kept no record keeps the directory as it is, and the reset says so). A new password can then be generated on the SSH page, once. This is the way out of a forgotten SSH password. [to be confirmed on the bench]
  - The card gets a new identity, as after a flash: new SSH host keys (a computer that logged in before warns that the host changed; see "Managing the key later") and a new `/etc/machine-id`. [to be confirmed on the bench]
  - It keeps: the card's software, its users (Imager's `user-data` and `meta-data` included), the login, SSH access and identity of a card set up with the installer, the read-only setup, and netplan files without a Wi-Fi network (a wired network).
  - Every file it removes that holds or held a secret (the bridge passwords, qFT8's own directory, the saved Wi-Fi networks and their half-written copies, the netplan files with a Wi-Fi network, Imager's seed file, cloud-init's files) is overwritten in place before it is removed. In qFT8's own directory and among cloud-init's files, only a file of at most 1 MiB with no second name is overwritten; any other is removed as it is (the reset says how many), so that nothing left there can hold the reset up. The old logs and the journal hidden under `/var/log` are removed; only cloud-init's logs among them are overwritten first. A password saved again (a Wi-Fi network, the card's own network, the bridge's password) leaves no old copy behind either: the file it replaces is overwritten before it is removed.
  - Last, before the card restarts, the reset asks the SD card to drop every unused block of both partitions (`fstrim`). That is what reaches the old copies no file names any more (qFT8 rewriting its own password, a log rotated away). It only asks: whether the SD card then really gives none of the old data back is the SD card's doing and cannot be promised from here, and an SD card may keep old contents in blocks of its own that no overwrite reaches either [to be confirmed on the bench]. When the card could not ask (no `fstrim`, or it failed, or took more than a minute), the answer page adds: "The card could not clear its unused space: before giving the card to someone else, flash it again." To be certain before handing a card to a stranger, flash it again in any case. The reset can take a few minutes [to be confirmed on the bench].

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

The Initialize page is the IC-705 emulator's again: it is shown only once the emulator is built. The TCI Server's radio is no longer chosen here; see the next section.

The emulator's part (the radio's model, its CAT port and its baud rate, for the IC-705 emulator; the emulator takes its position from gpsd, and the GPS port is chosen on the GPS tab) is not shown until the emulator is built; its two routes answer "Not here yet" until then.

### TCI page

Shown while the TCI Server is on or has failed. Under **TCI Server** it says what is served ("<radio> · <port> · <how it was found>") and the address for the program, or "no radio found" (TCI stays on, checks every 2 seconds and opens no port; it picks up the saved radio's USB cable plugged back in, and under Automatic a USB radio it knows by name, never a hat radio). **Detected radios** lists each port the last detection (switch-on or Detect again) looked at: radio, port, and how (by its USB name, by its ID reply, or why not: busy, could not open, no answer), with the detector's notes. GPS ports are left out and never opened: a u-blox (known by its USB maker), the QMX+'s second port, the port chosen on the GPS tab and the emulator's GPS port; a port that answers with NMEA is left alone and not listed either. **Choose radio for TCI server** has **Automatic** (the first USB radio, then Radio A, then Radio B) or one found radio; **Save** (`tci-save`) takes a choice at once, with no dialog: it opens no port and checks the choice against the list of the last detection, and refuses ("press Detect again first") when nothing was detected yet or the radio is not among those found answering. It then writes `TCI_PIN` and the radio's keys and restarts the server if it runs. A pinned radio is served only when detection confirms it, by its USB name or by its ID reply on its port: a pin to Radio A with Radio A empty, switched off or holding another radio gives no radio. With the pinned radio served, nothing else takes over until the next switch-on or Detect again; with no radio served, only the pinned radio is picked up (a USB radio again by its name). **Detect again** (`tci-detect --again`, the one detection the web user may start) stops TCI for up to about a minute, opens each port and asks it with the radio's ID command only, then starts TCI again; a connected program is cut off. On the Digirig Zero hat keep DIP 7 OFF unless RTS keying is needed: with it ON, a short RTS pulse when a port is opened is possible.

### qFT8 page

qFT8 is not in this repository, not installed by `make card-install`, and never downloaded by the card by itself. This page installs it, on a network with internet (the card's own network has none: join one on the Wi-Fi page first).

- **qFT8 on this card:** the version installed (or "not installed"), the latest release on qFT8's own release page with when it was looked up, and the version this card was tested with (`deploy/qft8.version`). The page looks the latest release up when it is opened and its answer is more than 15 minutes old (a minute, when the last lookup failed); "Check again" looks now.
- **Install**, or **Update to <version>** when a newer release is out, downloads the latest release, checks it, installs it, and runs the bridge once so that qFT8 unpacks itself (and, on a first install, makes its password). An update asks first. A bridge that is running is off for the whole install or update, a few minutes, and is started again afterwards, also when it fails; one that is off stays off; the password stays the same. Until it is done the bridge cannot be switched on from the Main page. "Downloading qFT8…", "Checking the download…" and "Installing qFT8…" are shown while it runs, and the page refreshes itself. A failure is shown with its reason, and a failed update leaves the card on the version it had.
- **The check:** the tested version is checked against the SHA-256 in `deploy/qft8.sha256`; any other against the checksum list of its own release, which is fetched first, before the bridge is stopped. That list catches a damaged download, but not a release that was changed at its source. When the latest release is newer than the tested version, the page says so.
- **Go back to <version>:** the card keeps the version an update replaced, and nothing older; the older ones are removed once the bridge is stopped, never while it runs. This button returns to it (asked first; the bridge is stopped for about a minute). Nothing is removed by it.
- **Remove qFT8:** shown when anything of qFT8 is on the card (also a qFT8 whose install never finished), below the other buttons, and asked first. It switches the bridge off (standby), ends any qFT8 still running outside the bridge, and deletes qFT8 from the card. It runs in the background: the page says "Removing qFT8…" with a busy bar until it is done, then "not installed" and Install. The bridge password and the settings are kept, so installing it again needs nothing new on the clients. If it fails, the page says "Removing qFT8 failed: <why>".
- **While qFT8 is downloaded, installed or removed** the page says which ("Downloading qFT8 <version>…", "Checking the download…", "Installing qFT8…", "Removing qFT8…"), shows a bar under it, and looks again every 3 seconds. While downloading the bar shows how far, for example "42 of 101 MB" (or "42 MB so far" when the release page did not say the size); otherwise it only shows that the card is busy.
- **Finish installing:** if the power went during an install's or update's last step, the run of the bridge in which qFT8 unpacks itself, the page says "qFT8 <version> has not finished installing." and offers this button instead (not asked first). It does that run alone, with a bridge that is running stopped for it and started again; nothing is downloaded and no internet is needed, whatever the latest version is. Until then the bridge cannot unpack itself on the read-only card and keeps restarting.

The bridge listens on Tailscale only with qFT8 3.45 or later. With an older qFT8 the Tailscale page says "The bridge cannot listen on Tailscale only until you update qFT8 to 3.45 or later" and the bridge keeps listening on the Wi-Fi; update qFT8 here.

`make bridge-install` still installs the tested version by hand from the Mac (section "qFT8 bridge").

### Tailscale page

Tailscale lets the card be reached from another network: a radio at home or at a remote site, operated from qFT8 on a device elsewhere, within your licence's rules for remote operation. It is optional. The page is there only while the Tailscale switch on the Main page is on; with the switch off its addresses lead to the Main page, and nothing is done. Tailscale is not in the image: the card downloads it from Tailscale's own site when you press **Install**, and checks the download before it is used.

**What the mark means.** Tailscale on the card, in version 1.1, ran on a real card at the bench on 2026-12-13: installed, joined, switched off and on, rebooted with the switch on and off, updated from its page, cut from the internet, and used by qFT8 through Tailscale for an FT8 contact. What the pages say, in quotation marks, is what the software draws. What no card has shown yet is marked [to be confirmed on the bench]. A mark inside a sentence covers that sentence; a mark after the last full stop of a paragraph or list item covers the whole paragraph or item.

**You need:** a Tailscale account (free for personal use); Tailscale on the device that runs qFT8, signed in to the same Tailscale network; qFT8 3.45 or later on the card (the qFT8 page); and the card on a Wi-Fi network with internet, as a Wi-Fi Client (the Wi-Fi page). On its own network, `Link-705`, the card has no internet, and Tailscale does not run there.

**What you give up. Read this before you press Connect:**

- **The card joins a Tailscale network once.** After the join the pages offer no Connect, no sign-out and no way to join another network. The pages ask nobody who they are, and a button that moved the card to another network would let anyone on its Wi-Fi put it in theirs. Only a factory reset takes the card out of its Tailscale network.
- **From the join on, SSH answers on the card's Tailscale address only, and only while Tailscale is connected.** Not on the Wi-Fi, not on the card's own network, not when Tailscale is switched off or broken: then SSH answers nowhere. Switching Tailscale off on a card that has joined ends every SSH session and stops SSH, and SSH cannot start while Tailscale is switched off (see "Tailscale switched off" below). The reason: the card keeps Tailscale's sign-in, and someone who could break Tailscale could otherwise log in from the Wi-Fi and take it. Only a factory reset undoes this. It holds for a card set up with `install.sh` as well, whose SSH was its owner's before. At the join an SSH session open from the Wi-Fi stops answering, and SSH from the Wi-Fi gets no answer from then on. On the card's own network and on a card set up with `install.sh` this is [to be confirmed on the bench].
- **SSH that does not come through Tailscale is dropped.** From the join on, the card has a second firewall rule of its own: whatever is sent to one of SSH's ports and does not come through Tailscale is dropped, IPv4 and IPv6. The rule is loaded before SSH starts and, while Tailscale is switched on, looked at by the card every few seconds and loaded again when it has gone. So a card whose SSH also listens elsewhere (started by `ssh.socket`, another `ListenAddress` in its configuration, no `/etc/ssh/sshd_config.d`, or a configuration that does not refuse logins from outside Tailscale) joins all the same: each of these is written to the system log, SSH keeps running, and it is reached through Tailscale or not at all. SSH's ports are read from SSH's own configuration (`sshd -T`, and `ssh.socket` when it is on) every time the rule is set up, and SSH does not start, also at boot, until the rule is in place; if it cannot be set up, SSH stays off. Switching Tailscale off takes it out of the card's memory once SSH is stopped (below); only a factory reset removes it for good. An `sshd` started by hand with other options, or with options in `/etc/default/ssh`, is not seen. On such a card, taking up a new `Port` or `ListenAddress` with `systemctl reload ssh` instead of a restart leaves SSH answering outside Tailscale until SSH is next started. While Tailscale is switched off there is no rule to take away: SSH is stopped then. A port once in the rule stays in it until the card restarts or is reset. A card from the image is not affected: its SSH listens on the Tailscale address alone. On a card without `/etc/ssh/sshd_config.d` the SSH page does not show the Tailscale address; SSH is filtered all the same. A real card has shown the case of a second `ListenAddress` added by hand; `ssh.socket`, a card without `/etc/ssh/sshd_config.d`, a card set up with `install.sh` and the factory reset's removal are [to be confirmed on the bench].
- **The card keeps the Wi-Fi away from its Tailscale address.** From the join on, the card has one firewall rule of its own (a packet filter): whatever is sent to its Tailscale address and does not come through Tailscale is dropped, so a device on the same Wi-Fi cannot reach SSH or the bridge there by a detour through the card's Wi-Fi address [to be confirmed on the bench]. Switching Tailscale off takes it out of the card's memory (its file stays). Only a factory reset removes it for good [to be confirmed on the bench].
- **The pages answer through Tailscale only while the card can be reached through it.** While the card is connected to Tailscale, whatever is sent to the pages and does not come through Tailscale is dropped by a third firewall rule of the card's own: a device on the same Wi-Fi that is not in your Tailscale network gets no answer from them. Every device in your Tailscale network can open them, with no login, and if SSH is on, try to log in. This is said on the page. The rule fails open, the opposite of SSH's: the card is made for use in the field, so it must never lock you out of its pages. Whenever the card cannot be reached through Tailscale the pages answer on the Wi-Fi as before: the card as its own network `Link-705` (also when a Wi-Fi Client finds none of its networks), Tailscale switched off, stopped or not yet connected after a boot, a sign-in that is no longer valid, and the internet gone while the Wi-Fi is still there. When the card is in doubt (Tailscale does not answer, the rule cannot be loaded) the pages answer on the Wi-Fi too: the rule lasts 30 seconds, and the card renews it every few seconds only while it is sure, so it lapses by itself. The rule lives in the card's memory only; a restart starts without it. Two limits: whoever can take the card's internet away (the Wi-Fi's owner, or anyone who switches its router off so that the card becomes `Link-705`) gets the pages on the Wi-Fi again after a few minutes, and the pages have no login either way; and root on the card can remove the rule by hand, which the card puts back within seconds. SSH is never part of this. Only a factory reset removes the rule for good. The card as `Link-705`, a sign-in that is no longer valid and the factory reset are [to be confirmed on the bench].
- **The first join is first-come.** Whoever is on the card's Wi-Fi can switch Tailscale on, install it and press Connect, as with the SSH password's Generate. It needs internet, so it cannot be done on `Link-705`. The Main page names the Tailscale network the card is in, so that a join that is not yours is seen: in the Address row under "Enter in qFT8 on the client" as part of the card's full Tailscale name while Tailscale is connected, and otherwise as a line in the Tailscale row ("in the Tailscale network ..."). The way back is the factory reset.

**The steps:**

1. On the Wi-Fi page make the card a Wi-Fi Client on a network with internet. On the qFT8 page check that qFT8 is 3.45 or later.
2. On the Main page press the switch in the Tailscale row. It says "Tailscale is On · not installed". The Tailscale tab appears, between Sound and qFT8.
3. On the Tailscale page press **Install** (it needs a Wi-Fi network with internet, which the page does not test for). The button is greyed out while the card is not a Wi-Fi Client; the page then points to the Wi-Fi page. The page says "Downloading Tailscale <version>…" with a bar, then "Checking the download…" and "Installing Tailscale…", and refreshes itself; a few minutes. Afterwards "Installed" shows the version, with the latest available and the version this card was tested with beside it, and the card is read-only again.
4. Before the Connect button the page says: "Once the card has joined, SSH answers on its Tailscale address only, and only a factory reset undoes the join." and "Once the card has joined, these pages answer through Tailscale only while the card is connected to it: this page stops answering from the Wi-Fi. Open the pages then from a device in your Tailscale network, by the card's name there (for example http://link705/) or its Tailscale address; your Tailscale app shows both." The example is the bridge's name in lower case; for a name that is not a plain host name the sentence ends "by the card's name there or its Tailscale address; your Tailscale app shows both." It says both again in the Sign in box, above the link. Press **Connect** only when you accept that.
5. The page shows a box "Sign in": "Open this link on your phone or computer and sign in to Tailscale:" and the link "Open the Tailscale sign-in". Open it and sign in with your Tailscale account. The page looks again every few seconds. If your Tailscale network asks an administrator to approve new devices, the page says "The card has signed in. An administrator of your Tailscale network has to approve it. The card waits for that." Approve it in Tailscale's console. When the card has joined, the page you watched this on stops answering from the Wi-Fi: open the pages from a device in your Tailscale network, by the card's name there (the bridge's name, for example `http://link705/`) or its Tailscale address, both shown in your Tailscale app.
6. When the card has joined, the page shows "Tailnet settings": the **State** ("connected"), the **Name** (the card's full name in Tailscale, for example `link705.example.ts.net`: the bridge's name, then your Tailscale network's name), the **Address** (for example `100.101.102.103`), the **Key expiry** (step 7), the **Bridge**: "listens on Tailscale only" ("not limited to Tailscale" while it listens on the Wi-Fi, "not running" while the bridge is off), and the **Web UI**: "answers through Tailscale only" ("answers on the Wi-Fi too" while the card's rule for the pages is not in force). A note at the foot of the page says: "While the card is connected to Tailscale, these pages answer through Tailscale only. Without Tailscale (no internet, the card as its own network Link-705, Tailscale switched off) they answer on the Wi-Fi as before." The bridge restarts once to move onto that address: a few seconds without the bridge. The Main page's Tailscale row now says "Tailscale is On · bridge listens on Tailscale only" with a green dot, and its **Address** is the card's Tailscale name and address. While Tailscale gives no full name (for example while it is stopped), the box shows the **Network** with the network's name alone instead of the Name [to be confirmed on the bench].
7. Switch key expiry off for this card: the last step of the join. The card cannot do it itself; you do it in Tailscale's console: open **Machines**, then this card's menu, then **Disable key expiry**. Before the join the page says so beside Connect and in the Sign in box: "After the sign-in one step is left: switch key expiry off for this card in Tailscale's console. This page shows whether it is done." After the join "Tailnet settings" has the row **Key expiry**: "on: the key runs out on <date>" while it is still on, with a notice under the box that says how to switch it off; "off" once it is done (reload the page to see it). When the card cannot tell (Tailscale gives no answer, or the card is not connected and Tailscale gives no date), there is no row, and the note at the foot of the page says it again. The Main page's Tailscale row says "key expiry is on" while it is on. If you leave it on, on that date the card's sign-in stops being valid: it drops out of your Tailscale network, SSH answers nowhere, and only a factory reset brings the card back [to be confirmed on the bench].
8. In qFT8 on the device, in the same Tailscale network, type the bridge's address by hand: qFT8 does not find the bridge by itself through Tailscale. The Main page shows both in "Enter in qFT8 on the client", the card's Tailscale name and its Tailscale address (for example `link705.example.ts.net or 100.101.102.103`); either can be typed. The password is the same as before.

The name the card gives Tailscale is the bridge's name, and follows it when it is changed on the Main page; whether Tailscale then changes the card's full name is up to Tailscale (see "The bridge's name" on the Main page). The card's settings in Tailscale are fixed, with nothing to set on the page: Tailscale's DNS settings and other devices' routes are not accepted, no exit node, no Tailscale SSH, no advertised routes.

**States on the page** (the "State" line of "Tailnet settings", from the card's Tailscale program): "connected"; "no connection to Tailscale (no internet)"; "stopped: the card is its own network, Link-705"; "sign-in no longer valid"; "not joined yet" (before the join, waiting for the sign-in); "waiting for approval" (before the join, when an administrator has to approve the card); "starting" (Tailscale has not said that it is running, or does not answer: a joined card that has just started, or has no internet, may show it until Tailscale connects). A real card has shown "not joined yet" and "connected"; which of the others it shows, and when, is [to be confirmed on the bench].

**The bridge, the pages and SSH, case by case:**

- *Tailscale connected:* the bridge listens on the card's Tailscale address only, and with qFT8 3.45 or later; a device on the same Wi-Fi that is not in your Tailscale network cannot use the radio. With an older qFT8 the bridge keeps listening on the Wi-Fi [to be confirmed on the bench]. The pages answer through Tailscale only. A connection that drops for a minute restarts nothing: Tailscale takes longer than that to call the card offline.
- *Tailscale switched off on the Main page:* Tailscale stops, and the bridge restarts once and listens on the Wi-Fi as before; the pages answer on the Wi-Fi at once, under the local name (see **Update** below). With Tailscale switched off the card runs no packet filter and performs as 1.0: none of the card's three firewall rules stays in its memory, nor any of the six empty tables Tailscale itself leaves behind when it stops (`ip` and `ip6` `filter`, `nat` and `mangle`). On a real card switched off from the page, every table was gone within 14 seconds, SSH was stopped with its sessions ended, and the pages answered on the Wi-Fi after 10 seconds. On a card that has joined, switching Tailscale off ends every SSH session and stops SSH first, and SSH cannot start while Tailscale is switched off; its rule is taken out only once SSH is clearly stopped and no session of it is left, and if SSH cannot be stopped or a session cannot be ended the rule stays and the page says so. A table of one of those six names that holds rules of its own (a firewall of yours on a card set up with `install.sh`) is left, and the switch-off counts as done. The page does not say so: the line about it is seen only when `tailscale off` is run by hand on the card, and `nft list tables` shows what stayed. The files of SSH's lock stay on the card until a factory reset. Switching Tailscale on again starts SSH again if it was on, and loads its rule before SSH starts. A card that has never joined has no rule at all, as 1.0. A firewall of your own under those six names, and an SSH that cannot be stopped, are [to be confirmed on the bench].
- *Tailscale switched off, and the card restarted:* nothing of the card loads a packet filter at boot, and SSH does not start. `ssh.service` is skipped by its start condition, not marked failed. An enabled `ssh.socket` is marked failed (its start step refuses), and so is `ssh.service` on a card that joined with an earlier build, until Tailscale is next switched on and its start step is brought up to date [to be confirmed on the bench].
- *The card as Access Point* (`Link-705`, also when a Wi-Fi Client finds none of its networks): Tailscale is not started, the page says "stopped: the card is its own network, Link-705", the bridge and the pages answer on the card's own network as before, and SSH answers nowhere [to be confirmed on the bench].
- *No internet:* a card that boots on a Wi-Fi network without internet (a phone's hotspot with no coverage) does not connect to Tailscale until it has internet; until then the bridge and the pages answer on the Wi-Fi as before [to be confirmed on the bench]. When the internet goes while the card is connected and the Wi-Fi stays, Tailscale calls the card offline after about 2½ minutes: the bridge then restarts once onto the Wi-Fi (a few seconds without the bridge) and the pages answer on the Wi-Fi. About a minute after the internet is back Tailscale calls the card online again: the bridge restarts once more onto the Tailscale address (again a few seconds), and the pages answer through Tailscale only. A qFT8 that used the bridge on the Wi-Fi meanwhile is cut off then. SSH still answers through Tailscale only: on a real card it went on answering through Tailscale over the local network while the internet was gone. After a power cut at a remote site the bridge comes up on the Tailscale address once Tailscale has connected: after a restart of a real card it started once, already on that address, and was not restarted.
- *A sign-in that stopped being valid* (key expired, or the card removed in Tailscale's console): the page says "This card's sign-in to Tailscale is no longer valid. A factory reset (Main page) allows a new one." The page offers no new sign-in, for the reason above. The pages answer on the Wi-Fi. The bridge goes back to the Wi-Fi only once Tailscale takes its address away from the card [to be confirmed on the bench]. SSH answers nowhere. [to be confirmed on the bench]
- *If the card's Tailscale address is changed in Tailscale's console:* the card follows it and moves SSH onto the new address; the pages keep answering through Tailscale only [to be confirmed on the bench].

**Update** appears when a newer version is out: "Update to <version>", asked first ("Tailscale is stopped while the new version is downloaded and installed, a few minutes, and started again by itself. A bridge that listens on Tailscale restarts."). Afterwards the card is read-only again. A failed update leaves the version that ran [to be confirmed on the bench]. While the latest version is not known, the button **Update** is greyed out, with "Look the latest version up first.", as on the qFT8 page. **Check again** looks the latest version up now. There is no button that removes Tailscale. To stop using it, switch Tailscale off with the switch on the Main page: the card stops Tailscale, and the pages and the bridge answer on the Wi-Fi as before, at `http://<bridge name>.local` (the bridge's name with `.local`, shown on the Main page). SSH stays shut. Only a factory reset takes Tailscale off the card [to be confirmed on the bench].

**When a join cannot be completed.** The card does not join if it cannot set up its packet filter (for SSH, and for its Tailscale address), cannot ask SSH for its configuration, or cannot write SSH's lock, for nothing is saved until all of these are in place. The Sign in box then says "The card is connected to Tailscale but could not finish joining: <reason>. Put that right over SSH through Tailscale or on the card itself (SSH from other networks may no longer answer) and the card finishes joining by itself; nothing is saved until then." The reasons, word for word:

- "SSH's lock could not be written"
- "SSH's configuration could not be checked"
- "the card's packet filter could not be set up, so the Wi-Fi cannot be kept away from the Tailscale address"
- "the card's packet filter could not be set up, so SSH from outside Tailscale cannot be kept out"

SSH that listens somewhere else is no reason any more: the card joins and drops it (see above). The packet filter needs the program `nft` (the package `nftables`), which the image and `install.sh` put on the card. The rule for SSH is set up first: a session open from the Wi-Fi stops answering at that moment and does not come back, also when the join then fails for another reason. The rule of a join that was not completed goes when the card restarts; once the join is done, it stays. Put the named thing right over SSH through Tailscale or on the card itself, and the card finishes joining by itself, with no new link. On a card from the image none of this happens. [to be confirmed on the bench].

**Leaving Tailscale: the factory reset.** Its confirmation says: "Tailscale is switched off, signed out when the card has internet, and removed, and SSH is no longer tied to it." The reset first tries to sign the card out of your Tailscale network (so that the card disappears from the network's list): through Tailscale when it runs, and also when Tailscale was switched off, as long as its program is still on the card and the card is on a Wi-Fi network: Tailscale is then started for the sign-out alone, from the saved sign-in, and stopped again (all in all about 30 seconds at most) [to be confirmed on the bench]. Then it switches Tailscale off and stops it, overwrites the saved sign-in on the SD card before deleting it, so that it cannot be read back from the card afterwards [to be confirmed on the bench], then removes the card's packet filter (its rule, and the file `/etc/link705/tailscale-filter.nft`), the rule for the pages, and the rule for SSH (with the two files that set it up before SSH starts, `/etc/systemd/system/ssh.service.d/10-link705-tailscale.conf` and `/etc/systemd/system/ssh.socket.d/10-link705-tailscale.conf`), then takes SSH's lock off (the lock file `/etc/ssh/sshd_config.d/10-link705-listen.conf` and `/etc/sysctl.d/90-link705-nonlocal-bind.conf`), then removes `/var/lib/tailscale` if it is there (the card's own Tailscale keeps nothing in it; a Tailscale started by hand does, and every file in it is overwritten before it is deleted), and last removes Tailscale's program. The filter, the rule for SSH and the lock stay when Tailscale could not be stopped or the sign-in could not be removed. A power cut during the reset never leaves the sign-in on the card with SSH free. The card cannot sign out when it has no internet at that moment, or when it is its own network (Link-705). The answer page ("The card is resetting") then says: "The card could not sign out of Tailscale: remove it from your network in Tailscale's console." That page is the last one the card shows before it restarts, and is easily missed: after every reset, look at Tailscale's console and remove the card there if it is still listed. On a card from the image SSH is then off again and "Generate" is offered again on the SSH page; on a card set up with `install.sh`, SSH answers on every address again, as before the join. Tailscale is gone and its switch is off: to join again, switch Tailscale on and install it, and **Connect** is offered once more. [to be confirmed on the bench].

On the read-only card the program is installed under `/opt/tailscale/`, and the sign-in is kept as a copy in `/etc/link705/tailscale.state` (readable by root only), written once, at the join, with the card opened for it and closed again. Tailscale's working files are in memory, filled from that copy at every start, so a running card writes nothing to the SD card for Tailscale, its log files included (they are kept in memory too).

### Update page

There only while **Updates** is switched on (Main page). The box **Link705 on this card** shows **This card** (its version), **Latest release** (with when it was looked up, and **Check again**), and **Betas**, a switch with "Betas are offered as well as releases." or "Only releases are offered.". Betas is off on a card on a release and on on a card on a beta until it is switched; a factory reset puts it back to that default. Switching it looks the latest release up again; it is greyed out while an update runs. Under the box is **Update to <version>**, asked first: the radio is put in standby, the card downloads the release's update file, checks it against the release's `SHA256SUMS`, installs it and restarts. Only newer versions are offered, whatever Betas says: a beta card that switches Betas off is offered the next release newer than its beta.

### SSH page

The last tab, **SSH**, with the box **SSH login**. It is there on a card flashed from the image, and on any card that has joined Tailscale. A card set up with the installer keeps its owner's login and SSH: until it joins Tailscale it has no SSH tab, and the page's address answers as an unknown address does [to be confirmed on the bench]. Out of the image SSH is off and the login `pi` has no password: nobody can log in, and nobody needs to, because everything is on these pages.

- **Generate** makes a password for the login (16 letters and digits in four groups, without the characters that are easily mixed up), switches SSH on, now and at every boot, and shows the password **once**, with the command to log in (`ssh pi@<address>`). The card keeps only the password's hash and cannot show it again. `sudo` on the card asks for the same password.
- It is generated **only once**. The card's pages ask nobody who they are, so a button that makes a new password would give a login to anyone on the same network. After "Generate" the button is gone, and the helper refuses a second time whatever a browser sends. **A forgotten password is replaced only after a factory reset**: after it SSH is off, the login has no password at all, and "Generate" is there once more. (A factory reset is open to anyone on the network too, but it empties the card and restarts it as "Link-705": it cannot go unnoticed.)
- **Switch SSH off** stops SSH, now and at every boot, and keeps the password; **Switch SSH on** brings it back with the same password. Neither shows or changes anything secret.
- Images up to 1.0-Beta2 shipped with SSH on and a public login (`pi` / `raspberry`). On a card from one of them the page is there too. While its login still has that password the box says so ("The login pi still has the public password of the image this card was made from (raspberry)."), and so does the Main page, in one line with a link to this page, so that it is not hidden behind a tab. "Generate" replaces it, once; "Switch SSH off" closes SSH. The card knows the public password by the record the old image left in `/etc/link705/default-login`, which a factory reset keeps; the reset removes the password, so the login has none.
- A card that has joined Tailscale says in the box: "This card has joined Tailscale: SSH answers only at its Tailscale address, <address>, and only while Tailscale is connected. Only a factory reset changes that." The page and its tab are then there on a card set up with the installer too, with only this sentence in the box. See "Tailscale page".
- With Tailscale switched off, a card that has joined says under that sentence: "Tailscale is switched off: SSH is stopped. It starts again when Tailscale is switched on (Main page)." The row SSH, the buttons and the notes are not drawn then: nothing on the page could take effect. A button sent anyway (a page drawn earlier) gets "Tailscale is switched off on this card: SSH is stopped. Switch Tailscale on first." and changes nothing.
- Apart from the Tailscale page, which speaks about SSH where Tailscale limits it, and the Main page's one line about the public password, this page is the only place on the pages that speaks about SSH. A second "Generate" sent by a browser (a reloaded page) simply gets the page again.
- The login is the one the image names in `/etc/link705/ssh-login` (`user=pi`; on older images `/etc/link705/default-login`). The helper is `/usr/local/lib/link705/ssh-login generate | on | off | reset`; `reset` is the factory reset's word.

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

## GPS and the time server on the card

The installer (`scripts/install-card.sh`) sets the card up for GPS (the design is `docs/2026-12-18-gps-design.md`, in the maintainer's working tree); a card needs a reboot after it for the boot settings below.

- **Packages:** `gpsd`, `chrony` and `pps-tools`. Debian's own gpsd units (`gpsd.service`, `gpsd.socket`, `gpsdctl@.service`) are masked and its `60-gpsd.rules` is overridden, so that gpsd never gets a port the card does not recognise; the card's `link705-gpsd.service` runs it.
- **Boot settings** in `/boot/firmware/config.txt`, in a block the installer keeps by itself (`gps-boot config`): `dtoverlay=pps-gpio,gpiopin=4,pull=down` (pulled down, so an unwired GPIO 4 gives no pulses), `dtparam=i2c_arm=on` and `dtoverlay=i2c-gpio,bus=3,i2c_gpio_sda=5,i2c_gpio_scl=6`.
  The original is kept once as `.link705-orig`. The Pi's serial port is not a GPS source, so the UART stays as the image has it and `/boot/firmware/cmdline.txt` is left alone. A block an earlier version wrote (with `enable_uart=1`) is replaced.
- **`i2c-dev`** is loaded at boot (`/etc/modules-load.d/link705-i2c.conf`).
- **chrony replaces systemd-timesyncd.** The card's `/etc/chrony/chrony.conf` is the card's own (Debian's is kept once as `.link705-orig`); the rest of chrony's configuration is written into `/run/link705/chrony` when GPS or the time server is switched. With GPS on, chrony reads gpsd's NMEA time from its shared memory (`refclock SHM`, refids `GPS0` to `GPS8`, one for each serial or USB GPS in the order gpsd opened them; the I2C feeders' pseudo-terminals (`/dev/ttyGPS0` for bus 3, `/dev/ttyGPS1` for bus 1) get none from gpsd, so each feeder writes its board's time to a unit of its own, `I2C1` (unit 13) or `I2C3` (unit 15)) and PPS from `/dev/pps0`. With the time server on, chrony has no `local` directive, so a card without GPS time tells its clients it is not synchronised. The drop-in's `ExecStartPre=+` runs `gps chrony-conf` as root: chrony.service itself runs as `_chrony`.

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

The bridge, `link705d` and the TCI server all need the radio's CAT port and sound card, so only one runs. Starting any one stops the others. The switches on the Main page do this; so do these targets:

```
make use-bridge           # the bridge runs now and at every boot
make use-link705d         # link705d runs now and at every boot
make use-tci              # the TCI server runs now and at every boot
make bridge-logs          # follow the bridge's log
make tci-logs             # follow the TCI server's log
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

The card does not choose a radio: everything below is chosen in qFT8 on the client. These are the settings for a TX-500MP with a LiNK500MP, and the Main page no longer shows them. **One of them protects the radio: read it first.**

- [ ] **Never select a CW mode in qFT8.** With this setup the radio transmits continuously in CW and CW-R.
- [ ] qFT8: Settings, DEVICE CONFIGURATION, Radio connection: "qFT8 bridge". Pick the bridge by its name (`Link-705` on a fresh card; `TX-500MP` on a card set up before 2026-12-01) and enter the password.
- [ ] Radio type: **Lab599 TX-500MP** (in qFT8 since December 2026). It finds which CAT protocol the radio speaks (Lab599's own or Kenwood TS-2000) and selects DIG itself (`MD6;`), so DIG need not be selected by hand. Do **not** use "Kenwood TS-2000": it sends `MD2;` with every frequency change, which takes the radio out of DIG.
- [ ] Radio port on the bridge: choose the CAT port by hand, never AUTO. It is the entry containing `709d3b5f`. The other two are the GPS and the LiNK500MP's TNC.
- [ ] Speed 9600. Keying by CAT.
- [ ] Sound device on the bridge, receive and transmit: the entry named `Device`, for example `Device [plughw:0,0]`. The number changes between boots. `alsa_playback.java [default]` is not the one. With no sound server (since 2026-12-01) the bridge lists both `Device [default]` and `Device [plughw:0,0]`; on the spare card the client used `Device [default]`, and qFT8 warns that it cannot set the transmit level of that one.
- [ ] Check again that no CW mode is selected in qFT8.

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

## TCI server

`link705-tci.service` runs `/usr/local/lib/link705/tci-run` as the user `link705` (groups `dialout` and `audio`), with `/etc/link705/tci.env` as its environment (template: `deploy/tci.env.example`, made once by the installer, put back by the factory reset).

- **Before every start** `tci-precheck` refuses a start whose `tci.env` is missing, whose radio (when one is named) lacks its port, baud rate or sound device, for a Hamlib radio its model or `rigctld` (package `libhamlib-utils`), or without the server (`/usr/local/lib/link705/tci/link705tci`). A `tci.env` that names no radio is not refused: the server waits for one (every 2 seconds, opening no port; see "TCI page"). Then, and after every stop, `tci-run rx` returns the radio to receive: `RX;` with benchprobe for the TX-500MP (`CAT_DRIVER=lab599`), PTT off with `rigctl` for a Hamlib radio. A failure there (radio off, cable out) is ignored.
- **Serving:** for a Hamlib radio `rigctld -m HAMLIB_MODEL -r CAT_DEVICE -s CAT_BAUD -T 127.0.0.1 -t RIGCTLD_PORT` first, then `python3 -m link705tci` once rigctld's port answers. On a stop the server goes first (it unkeys a keyed radio), then rigctld. When either ends by itself the other is stopped and the unit restarts two seconds later, with the return to receive in between. A USB radio unplugged while served is no failure: the server and rigctld are stopped and the same run goes back to waiting for a radio (no restart, so the pages say "no radio found", not failed), and serves it again when it is plugged back in.
- **The server's own keys** (`TCI_PORT`, `TCI_MAX_TX_SECONDS`, `TCI_TX_BUFFER_MS`, `RIGCTLD_PORT` and `TCI_BIND` are kept by detection and by a save on the TCI page; edit them between `sudo remount` and `sudo remount ro`, then switch TCI off and on): `TCI_PORT` (40001), `TCI_MAX_TX_SECONDS` (180, the key-down limit), `TCI_TX_BUFFER_MS` (300, transmit audio asked for ahead), `RIGCTLD_PORT` (4532), and `TCI_BIND` (empty: every address; clients from outside the card's own networks are refused in any case). Detection and Save write `TCI_AUDIO_CHANNEL` (mono, left or right: one side of a stereo card, set for the Digirig Zero hat's radios), `TCI_PIN` and `TCI_FOUND_HOW` along with the radio's own keys, so a change to them by hand is overwritten (do not edit).
- **The QMX+'s profile** (`deploy/radios/qmx.model`): Hamlib model 2057 at 115200 baud, TCI's `digu` sent as Hamlib's `PKTLSB` (the QMX+'s `MD6;`, its digital mode; Hamlib's `PKTUSB` sends `MD9;`, in which it gave no decodable signal) and no `digl` (`HAMLIB_DIGU=PKTLSB`, `HAMLIB_DIGL=none`). See `docs/bench-results.md`.

## Config fields

`/etc/link705/config.json` (template: `deploy/config.example.json`). Unknown fields are rejected, so a typo stops the daemon at start. Save on the Initialize page writes `radio_model`, `cat_device`, `cat_baud` and `audio_device`, and removes an old `gps_device` (the GPS port is chosen on the GPS tab and kept in `/etc/link705/gps.env`, not here); the installer makes the file once and never changes it.

| Field | Meaning | Default / example |
| --- | --- | --- |
| `cat_device` | Serial device for the TX-500MP CAT port (TS-2000 mode) | empty; set by Save on the Initialize page |
| `cat_baud` | CAT baud rate (8N1) | 9600 |
| `gps_device` | Serial device that delivers NMEA from the GPS | empty; Save on the Initialize page removes it (the installer has carried it over to `/etc/link705/gps.env`, where the GPS tab keeps the GPS port); the emulator ignores it |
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
