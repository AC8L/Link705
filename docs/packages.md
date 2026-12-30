# Link705 on a Linux computer (experimental)

These packages are experimental. The Link705 card on a Raspberry Pi Zero 2 W is the only fully tested way to run Link705 so far. That card is made from the ready image, or by a manual build on your own Raspberry Pi OS card with `install.sh`.

A package runs Link705's pages, its TCI Server and Varanny with XARA as a
program on the computer your radio is plugged into. You do not need a Link705
card for it. If you have a card, you need none of these files.

| Your computer | File | Section |
|---|---|---|
| A Raspberry Pi with Raspberry Pi OS (64-bit) or Debian, or another ARM computer with Debian or Ubuntu 24.04 | `link705-<version>-linux-arm64.deb` | [deb](#deb) |
| A PC with Debian or Ubuntu 24.04 | `link705-<version>-linux-amd64.deb` | [deb](#deb) |
| An ARM computer (64-bit) with another Linux | `link705-<version>-linux-aarch64.AppImage` | [AppImage](#appimage) |
| A PC (64-bit) with another Linux, Ubuntu 22.04 for example | `link705-<version>-linux-x86_64.AppImage` | [AppImage](#appimage) |

There is no file for a 32-bit Raspberry Pi OS. `uname -m` prints `aarch64` on
a 64-bit ARM system and `x86_64` on a PC.

Download the file from the newest release on the
[releases page](https://github.com/AC8L/Link705/releases). Betas are marked
"Pre-release" there. If a release has no file for your computer, take the one
before it.

## Check the download

Download `SHA256SUMS` from the same release into the same folder. In that
folder:

```
sha256sum -c --ignore-missing SHA256SUMS
```

It must print the name of your file and `OK`. The files are not signed: this
is the check.

## First steps

Install or start Link705 first: see [deb](#deb) or [AppImage](#appimage). Then,
with the radio on a dummy load the first time:

1. Open `http://localhost:8705` in a browser on that computer. After
   installation everything is off.
2. On the **Main** page, switch the **TCI Server** or **Varanny** on. Only one
   of them runs at a time. The **Radio** tab is there while one of them is on.
   Do this only in a network you trust: see [Who can reach it](#who-can-reach-it).
3. On the **Radio** tab, press **Detect**, or choose your radio and press
   **Save & Apply Settings**. Until a radio is saved, TCI and Varanny wait for one. Switching
   them on does not look for a radio, as it does on a card.
4. For Varanny, enter your callsign on the **Varanny** tab and press **Save**.

**Detect** recognises the Lab599 TX-500MP and the QRP Labs QMX+. It opens the
computer's USB serial ports to ask which radio is there, and opening a port can
key a radio for a moment. If a device on another port must not be disturbed,
unplug it first, or choose the radio yourself.

The README describes the rest: [the radio](../README.md#the-radio-for-tci-and-varanny),
[TCI Server](../README.md#tci-server) and
[Varanny](../README.md#winlink-with-radiomail-varanny-and-xara). It is written
for the card. Where it names the card's address, use your computer's: the
**TCI** and **Varanny** tabs show it. One thing to know before you read on: a
package's TCI Server and rig control also let in addresses of your Tailscale
network (see [Who can reach it](#who-can-reach-it)).

**Never use CW or CW-R on the TX-500MP: the radio then transmits
continuously.** Link705 refuses these modes. Do not choose them on the radio
either.

## Who can reach it

**The pages** open only on the computer itself, for anyone who is logged in on
it. To open them from another computer, run this there:

```
ssh -L 8705:127.0.0.1:8705 <user>@<computer>
```

Leave it running and open `http://localhost:8705` on that other computer.

The line `PAGES_LISTEN=network` in the file `station.conf` opens the pages to
the network. **The pages have no login, and whoever opens them can key your
transmitter.** The file is in the settings folder, which the sections below
name; the deb's can be changed only with `sudo`. Start Link705 again after the
change. The address is then `http://<computer>:8705`, with the computer's name
or its IP address.

**The radio's services** are open to the network while they are in use, and none
of them has a password. **While TCI or Varanny is on, anyone on the same network
can key your transmitter**: on your Wi-Fi at home, and just as well in a café or
on a campus. Do not switch them on in a network you do not trust. If your
computer has a public address and no firewall, Varanny's and XARA's ports can be
reached from the internet. Your computer's firewall can limit who reaches the
ports below.

| Port | What it is | Open while | Who is let in |
|---|---|---|---|
| 40001 | TCI Server | TCI is on | everyone on the same network; private and Tailscale addresses |
| 8273 | Varanny | Varanny is on | anyone who can reach the port |
| 4532 | Rig control | a program has started the modem through Varanny | everyone on the same network; private and Tailscale addresses |
| 8300, 8301 | XARA, the modem | the same | anyone who can reach the port |
| 8085 | XARA's page, to look at only | the same | anyone who can reach the port |

Port 40001 opens only once there is a radio, and port 8273 only once there are a
radio and a callsign. While TCI is on, port 4532 can be open too, but only on the
computer itself, for anyone who is logged in on it. While TCI and Varanny are
off, all of these ports are closed.

## deb

For a computer that runs Link705 all the time, beside whatever else it does.
Link705 then starts with the machine.

It is made for Debian 12 and 13, Raspberry Pi OS 12 and 13 (64-bit) and Ubuntu
24.04. On Ubuntu 22.04 `apt` refuses it, because the Flask and Waitress there
are too old: use the [AppImage](#appimage).

**Install**, in the folder with the file:

```
sudo apt install ./link705-<version>-linux-arm64.deb
```

On a PC the name ends in `linux-amd64.deb`. `apt` also installs what Link705
needs from your distribution.

The package adds one program, one service named `link705`, and one system user
named `link705`. The service runs as that user, not as root. The user is put
into the groups `dialout` and `audio`, which may open the radio's serial port
and its sound device; your own user does not need them for this.

| | |
|---|---|
| Settings | `/var/lib/link705-station` |
| Log | `journalctl -u link705` |
| Stop, until the next start of the computer | `sudo systemctl stop link705` |
| Start | `sudo systemctl start link705` |
| Start again after a change in the settings folder | `sudo systemctl restart link705` |

**Upgrade:** install the newer file with the same line. Link705 stops, returns
the radio to receive, and starts again. The settings stay, and TCI or Varanny
is on again if it was on before.

**Remove:** `sudo apt remove link705` keeps the settings and the user.
`sudo apt purge link705` deletes both.

Before you remove or upgrade Link705, leave the radio plugged in and switched
on, and look at it afterwards. With its cable out it cannot be returned to
receive, and the removal does not always say so. If the radio is transmitting,
switch it to receive yourself, or switch it off.

**When it does not install or start:**

- On a Link705 card, or a Pi set up with `install.sh`, the package refuses to
  install. That computer has all of this already.
- The other way round, before you run `install.sh` on a computer with this
  package, purge the package.
- The service needs port 8705. If another program has it, a Link705 AppImage
  for example, the service does not start. End that program, then run
  `sudo systemctl start link705`.

## AppImage

For trying Link705 without installing it, and for Linux systems without a deb.
It is one file, and it runs as your own user, never as root.

It needs:

- glibc 2.35 or newer and bash 5.1 or newer. Ubuntu 22.04 and Debian 12 have
  them, and so do later ones;
- ALSA's library, `libasound.so.2`: the package `libasound2`, or
  `libasound2t64` on Debian 13 and Ubuntu 24.04;
- the program `ip`: the package `iproute2`;
- FUSE: the package `fuse3`. Without it, see below.

**Start**, in the folder with the file:

```
chmod +x link705-<version>-linux-x86_64.AppImage && ./link705-<version>-linux-x86_64.AppImage
```

On an ARM computer the name ends in `linux-aarch64.AppImage`. On a desktop it
also opens the pages in your browser.

Without FUSE, put `--appimage-extract-and-run` after the file's name, before
any other word. The file is then unpacked into a temporary folder each time:

```
./link705-<version>-linux-x86_64.AppImage --appimage-extract-and-run
```

| Word after the file's name | What it does |
|---|---|
| none | starts Link705 and opens the pages in the browser |
| `serve` | starts Link705 without a browser |
| `stop` | stops the Link705 that is running |
| `--version` | prints the version |

**Link705 runs on after you close the browser.** Stop it with `stop`, or with
Ctrl-C in its terminal. Closing its terminal stops it too, also when it was
started with `nohup`. On a desktop, logging out is meant to stop it as well, but
nobody has tried that yet: use `stop` before you log out.

When Link705 stops, it tries to return the radio to receive. **Look at the radio
after every stop.** If Link705 could not return it, it says so where it was
started: in that terminal, or as a message on the desktop. A `stop` given in
another terminal can end without a word even then, so silence does not mean that
the radio is in receive. If the radio is transmitting, switch it to receive
yourself, or switch it off.

**The radio's serial port.** Your user must be in the group that may open it.
Link705 says so at its start if you are not. Run the command for your system
once, then log out and in again.

Debian, Ubuntu and Fedora:

```
sudo usermod -aG dialout "$USER"
```

Arch:

```
sudo usermod -aG uucp "$USER"
```

**Sound.** On a desktop the login gives you the sound devices. If you log in
over SSH, your user must be in the group `audio`; then log out and in again:

```
sudo usermod -aG audio "$USER"
```

**Settings and log:** `~/.config/link705`, with the log in `link705.log`. If
`XDG_CONFIG_HOME` is set, the folder is `link705` in there.

**Upgrade:** stop Link705, replace the file with the newer one, and start it.
The settings stay.

**Remove:** stop Link705, then delete the file and the folder
`~/.config/link705`.

Before you stop it for either, leave the radio plugged in and switched on, and
look at it afterwards.

**When it does not start:** it refuses a Link705 card and a Pi set up with
`install.sh`, which have all of this already. It also needs port 8705, so it
does not run beside the deb: remove one of the two.

## Sound on Linux: PipeWire and PulseAudio

Most desktops run PipeWire or PulseAudio. They can hold the radio's sound
device, so that Link705 finds it busy. They can change its levels, and they can
send the computer's own sounds to the radio, which then go on the air. Link705
does not change them. In your sound settings:

- choose another output as the default, not the radio;
- set the radio's device to "Off". In the program `pavucontrol` this is the
  device's profile on the Configuration tab.

Link705's **Sound** page shows and sets the levels of the saved radio's USB
sound device only. Until you save levels there, Link705 sets that device to its
defaults each time TCI or Varanny starts: 100 % in both directions. That can be
too much for a radio other than the TX-500MP. Lower the transmit level with the
radio on a dummy load.

## ModemManager and brltty

Many desktops have these two programs, for mobile modems and for braille
displays. They may open the radio's serial port when it is plugged in, and that
can key some radios. Nobody has tried this with Link705 yet. The first time,
plug the radio in with a dummy load on it. Link705 does not change these
programs.

## What is not in the packages

- the qFT8 bridge (qFT8 itself runs on these computers)
- TCIBridge
- the Digirig Zero hat
- GPS and the time server
- the Wi-Fi, SSH and Tailscale pages
- updates from a page
- the read-only disk

For these, use a card: see the README's
[Quick start](../README.md#quick-start).

## New versions

Nothing in a package looks for a new version. Watch the
[releases page](https://github.com/AC8L/Link705/releases), and upgrade as
described under [deb](#deb) or [AppImage](#appimage).

## If the computer stops while transmitting

Link705 returns the radio to receive when TCI or Varanny is switched off, when
Link705 is stopped, and when its main program is killed. It cannot do that:

- when the computer freezes, goes to sleep or loses power;
- when the radio's cable is out;
- when the PTT method is **VOX / None**: only the radio's own VOX ends the
  transmission then;
- when every part of the AppImage is killed at the same moment. It then tries
  at its next start, unless you have logged out or restarted the computer since.

Set the radio's own transmit time-out, if it has one. If the radio stays in
transmit, switch it to receive yourself, or switch it off.

## Tested with

Only automatic tests so far, on 2026-12-29, in containers on a Mac with Apple
silicon: no real Linux computer, no radio, no sound device and no desktop. That
a test passed in a container does not show that Link705 works with your radio.

| File | Passed all its tests in containers of | How |
|---|---|---|
| deb, `linux-arm64` | Debian 12, Debian 13, Ubuntu 24.04 | directly |
| deb, `linux-amd64` | Debian 12, Debian 13, Ubuntu 24.04 | under emulation only |
| AppImage, `linux-aarch64` | Ubuntu 22.04, Debian 12, Debian 13, Ubuntu 24.04 | directly |
| AppImage, `linux-x86_64` | Debian 12 only | under emulation only |

The test of a deb has 35 steps, that of an AppImage 52. The files tested were
not built by GitHub, as those of a release are.

## Not yet tried

- either package with a real radio, or with real sound
- PipeWire, PulseAudio, ModemManager and brltty beside the radio
- a Raspberry Pi with Raspberry Pi OS (Debian's containers stood in for it)
- a real Linux computer of either kind, ARM or PC
- a real Linux desktop: a double click on the AppImage, the deb's entry in the
  menu, and logging out
- Fedora and Arch
- an upgrade from one published version to the next

Reports of what works, and what does not, are welcome as
[issues](https://github.com/AC8L/Link705/issues).

## Licences and source

Link705 is under the MIT License. The licence texts of all parts are in the
folder `share/licenses` of each package:

- deb: `/usr/lib/link705/share/licenses`
- AppImage: run the file with `--appimage-extract`. It unpacks itself into the
  folder `squashfs-root`; the texts are in
  `squashfs-root/usr/lib/link705/share/licenses`.

The source code of the GPL and LGPL parts is
`link705-<version>-package-sources.tar.gz`, beside the packages on the releases
page. You do not need it to run Link705.
