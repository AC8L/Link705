<p align="center">
  <img src="web/link705web/static/logo.svg" alt="Link705" width="96">
</p>

<h1 align="center">Link705</h1>

<p align="center">
  <b>A pocket-sized network appliance that puts your HF radio on Wi-Fi,<br>
  so you can operate your ham radio from an iPhone or iPad with qFT8 and TCI clients, from anywhere.</b>
</p>

<p align="center">
  <a href="https://github.com/AC8L/Link705/actions/workflows/build-image.yml"><img src="https://github.com/AC8L/Link705/actions/workflows/build-image.yml/badge.svg" alt="Build image"></a>
  <a href="https://github.com/AC8L/Link705/releases"><img src="https://img.shields.io/github/v/release/AC8L/Link705?include_prereleases&label=image" alt="Latest image"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
  <img src="https://img.shields.io/badge/Raspberry%20Pi-Zero%202%20W-c51a4a?logo=raspberrypi&logoColor=white" alt="Raspberry Pi Zero 2 W">
</p>

<p align="center">
  <a href="docs/screenshots/enclosure/tx500mp-with-enclosure.jpg"><img src="docs/screenshots/enclosure/tx500mp-with-enclosure.jpg" width="170" alt="A Lab599 TX-500MP standing upright on 7.074 MHz, with Link705 in its black 3D-printed enclosure fixed to the radio's right side, the dome over the GPS antenna facing out. The photo's background and the enclosure's cables are cut away"></a><a href="docs/screenshots/enclosure/qmx-with-enclosure.jpg"><img src="docs/screenshots/enclosure/qmx-with-enclosure.jpg" width="430" alt="A QRP Labs QMX+ seen from behind, with Link705 in its flat black 3D-printed enclosure fixed to the radio's side; the end of the enclosure that faces the camera has the slot for the SD card and the button. A braided USB cable runs from the radio's back panel to the card. A power splitter cable has one plug in the radio's DC socket and the other joined to the card's power lead, and its socket for the power supply lies free in front. The photo's background is cut away"></a>
  <br>
  <sub>Link705 on a Lab599 TX-500MP (<a href="#type-a-digirig-zero-and-gps">Type A</a>) and on a QRP Labs QMX+ (<a href="#type-b-usb-zero2go-omini-for-the-qmx">Type B</a>), each a Raspberry Pi Zero 2 W in a 3D-printed enclosure</sub>
</p>

---

<table>
  <tr>
    <th>Main</th>
    <th>Wi-Fi</th>
    <th>Sound</th>
  </tr>
  <tr valign="top">
    <td align="center"><a href="docs/screenshots/Main-Provisioned.png"><img src="docs/screenshots/Main-Provisioned.png" width="190" alt="The Main page of a card on 1.5-beta10: the TCI Server switched on with TCIBridge (beta) chosen, the qFT8 Bridge, Varanny, Hamlib Streaming (Experimental), Tailscale, GPS, the Time server and Updates switched off; below them the address (covered), password and bridge name to enter in qFT8, the fields for a password and a bridge name of your own, and the reboot, shut down and factory reset buttons"></a></td>
    <td align="center"><a href="docs/screenshots/Wi-Fi.png"><img src="docs/screenshots/Wi-Fi.png" width="190" alt="The Wi-Fi page of a card that is a Wi-Fi Client: the switch between Access Point and Wi-Fi Client, the networks found nearby with the fields for a network's name and password, and the saved networks"></a></td>
    <td align="center"><a href="docs/screenshots/Sound.png"><img src="docs/screenshots/Sound.png" width="190" alt="The Sound page of a card with the Digirig Zero hat: what the levels mean, the hat's box with Radio A and Radio B each at the TX-500MP's 75 % to the radio and 13 % from it, and qFT8's own transmit level"></a></td>
  </tr>
  <tr>
    <th>Radio</th>
    <th>TCI</th>
    <th>Varanny</th>
  </tr>
  <tr valign="top">
    <td align="center"><a href="docs/screenshots/Radio.png"><img src="docs/screenshots/Radio.png" width="190" alt="The Radio page of a card on 1.5-beta6, headed Radio Configuration: the line Rig Status: Connected (Lab599 TX-500MP), the field to filter the radio models, the transceiver model from Hamlib's list, the serial / CAT port (the Digirig Zero hat's Radio B), the CAT baud rate, the PTT method and the USB audio interface, the button Save &amp; Apply Settings, and below it the Detect button"></a></td>
    <td align="center"><a href="docs/screenshots/TCI.png"><img src="docs/screenshots/TCI.png" width="190" alt="The TCI page of a card on 1.5-beta10 with TCIBridge chosen: the choice between the card's own server and TCIBridge (beta), and what is served: TCIBridge, a TX-500MP on the Digirig Zero hat's Radio B, and the address to enter in the program"></a></td>
    <td align="center"><a href="docs/screenshots/Varanny.png"><img src="docs/screenshots/Varanny.png" width="190" alt="The Varanny page: the radio served, the modem's name and ports for RadioMail, the addresses of Varanny, rig control and XARA's page, the callsign, the radios detected on the hat's two ports, and the Detect again button"></a></td>
  </tr>
  <tr>
    <th>GPS</th>
    <th>qFT8</th>
    <th>SSH</th>
  </tr>
  <tr valign="top">
    <td align="center"><a href="docs/screenshots/GPS.png"><img src="docs/screenshots/GPS.png" width="190" alt="The GPS page: what the card uses (no fix yet), the time (the time server is off), the source found (a PA1010D on I2C, GPIO 5 and 6, no signal), and the choice of a GPS port for a GPS the card cannot recognise"></a></td>
    <td align="center"><a href="docs/screenshots/qFT8-Installed.png"><img src="docs/screenshots/qFT8-Installed.png" width="190" alt="The qFT8 page: the installed version, the latest version available, the version the card was tested with (older than the one installed), and the Remove button"></a></td>
    <td align="center"><a href="docs/screenshots/SSH.png"><img src="docs/screenshots/SSH.png" width="190" alt="The SSH page: SSH is on for the login pi, with the button Switch SSH off"></a></td>
  </tr>
  <tr>
    <th>Tailscale</th>
  </tr>
  <tr valign="top">
    <td align="center"><a href="docs/screenshots/Tailscale.png"><img src="docs/screenshots/Tailscale.png" width="190" alt="The Tailscale page of a card on 1.1: the installed, the latest and the tested version of Tailscale, and the card's state in its Tailscale network: connected, its name and address (covered), key expiry off, the bridge listening on Tailscale only, the pages answering through Tailscale only"></a></td>
  </tr>
</table>

| Page | What it does |
|---|---|
| **Main** | Switch the **qFT8 Bridge** on and off and see its state. Switch on the **TCI Server**, **Varanny** or **Hamlib Streaming (Experimental)** instead: only one of these and the bridge holds the radio, so switching one on switches the others off, and all off is standby. The switches for **Tailscale**, **GPS**, the **Time server** and **Updates**. Below them: the name and password to enter in qFT8, a password or name of your own, reboot, shutdown, and a **factory reset** that returns the card to the state a fresh install leaves it in, with its users kept, without reflashing. It also removes the logs from before the card became read-only, which can hold a Wi-Fi password set in Imager, and it signs the card out of Tailscale and removes Tailscale. Every file it removes that held a secret is overwritten first, and it asks the SD card to drop its unused space; whether old data can then still be read is up to the SD card, so flash the card again before giving it to someone else (the page says so when the card could not ask). |
| **Wi-Fi** | Switch the card between Access Point (its own network) and Wi-Fi Client (a network nearby); rename the card's own network or change its password; join and forget saved networks. |
| **Sound** | Transmit and receive levels of every USB sound device and of the Digirig Zero hat, with defaults for a device you have not saved, kept across reboots. |
| **qFT8** | Install, update, go back to an earlier version or remove qFT8, with a progress bar. Shows the installed and the latest version. |
| **Tailscale** | Shown only while the Tailscale switch on the Main page is on. Install or update Tailscale, with a progress bar; join your Tailscale network once, with a sign-in link; see the card's state, its name and the address to type into qFT8. |
| **SSH** | The **SSH login** of a card flashed from the image (SSH is off until you generate a password there). Shown on a card flashed from the image, and on any card that has joined Tailscale, where it says that SSH answers only at the card's Tailscale address. |
| **GPS** | Shown only while the GPS switch on the Main page is on. What the card uses, the time, every GPS source with its state, and the choice of a GPS port for a GPS the card cannot recognise. See [GPS and the time server](#gps-and-the-time-server). |
| **Radio** | Shown while the TCI Server, Varanny or Hamlib Streaming is on or has failed. The radio they serve: its status, model, CAT port, baud rate, PTT method and sound card, and **Detect**. See [The radio for TCI and Varanny](#the-radio-for-tci-and-varanny). |
| **TCI** | Shown while the TCI Server is on or has failed. Which TCI server runs, what is served, and the address for your program. See [TCI Server](#tci-server). |
| **Varanny** | Shown while Varanny is on or has failed. What it serves, the modem to choose in RadioMail, and the callsign the modem identifies with. See [Winlink with RadioMail](#winlink-with-radiomail-varanny-and-xara). |
| **Hamlib** | Shown while Hamlib Streaming (Experimental) is on or has failed. What is served, the address and port for your program, the Hamlib version and the limits. See [Hamlib Streaming (Experimental)](#hamlib-streaming-experimental). |
| **Update** | Shown only while the Updates switch on the Main page is on. The card's version, the latest release, and the button that updates the card. See [Updating a card](#updating-a-card). |
| **Digirig Zero hat** | Not a page of its own: fit the [hat](#digirig-zero-hat) and the card finds it at boot. The Sound page shows it as one box with the transmit and receive levels of Radio A and Radio B, with defaults for the TX-500MP, and the bridge offers its serial ports to qFT8: `/dev/ttySC0` for Radio A, `/dev/ttySC1` for Radio B. |

Every page answers at `http://10.42.0.1` on the card's own network. On
another network, use the address the Main page shows for the card (its
bridge name, for example `http://link705.local` on a card whose bridge has not been given a name). [`docs/pi-setup.md`](docs/pi-setup.md)
describes them in full.

## Why Link705

An iPhone or iPad cannot drive a radio over a USB cable. For field operators
that has meant carrying a laptop just to run FT8. Link705 replaces the
laptop with a **Raspberry Pi Zero 2 W**, small enough to tape to the back of a
radio, which runs on a few hundred milliamps from the radio's power or a USB
power bank:

```
  iPhone / iPad                 Raspberry Pi Zero 2 W               Radio
 ┌─────────────┐    Wi-Fi     ┌────────────────────────┐    USB    ┌──────────┐
 │    qFT8     │ ◄──────────► │  Link705               │ ◄───────► │ CAT +    │
 │  (the app)  │              │  qFT8 bridge (headless)│           │ audio    │
 └─────────────┘              └────────────────────────┘           └──────────┘
```

- **Lightweight and field-ready.** No laptop, no monitor, no keyboard, no
  internet. Power it up and it is a network of its own, ready for your device.
- **Made for qFT8 on iOS.** The card runs qFT8's own bridge, headless. qFT8
  on the iPhone or iPad sees the radio as if it were plugged straight into it:
  CAT control, receive audio and transmit audio, all over Wi-Fi.
- **Not only for iOS.** iPhone and iPad users gain the most, since their
  devices have no other way to reach a radio. But the bridge works with qFT8
  on **any platform it runs on**: Android phones and tablets, Windows,
  macOS and Linux: any device with qFT8 can operate the radio over Wi-Fi,
  with no cable to it.
- **A path to remote operation.** The bridge works over an ordinary network
  connection, so it does not have to be on the same Wi-Fi. The card can join
  your [Tailscale](https://tailscale.com) network, so that a radio at home or
  at a remote site can be operated from qFT8 anywhere you have internet,
  within your licence's rules for remote operation. Tailscale is optional
  and off until you switch it on; it is not in the image, and the card
  downloads it only when you press **Install** on its Tailscale page. See
  [Remote operation with Tailscale](#remote-operation-with-tailscale).
- **Nothing to configure for qFT8.** Your radio's type, port and sound
  device are chosen in qFT8 on your device, as usual. The card passes every
  radio plugged into it straight through. (The TCI Server, Varanny and
  Hamlib Streaming are told the radio once, on the [Radio tab](#the-radio-for-tci-and-varanny).)
- **Managed from a browser.** A small web interface handles Wi-Fi, sound
  levels, the bridge's password, installing and updating qFT8, Tailscale,
  reboot, shutdown and factory reset.

## Standing on the shoulders of giants

### qFT8, by Luis Quesada Torres, HB9IPH

None of this would exist without [**qFT8**](https://qft8.com). Luis has
written a remarkable piece of software: a free FT8/FT4/JS8 station with no
ads and no account, its decoders and encoders written from scratch, plug and
play with well over a hundred radios, running on Android, iOS, Windows, macOS
and Linux. Its **bridge mode** is what makes Link705 possible: one copy of
qFT8 runs headless next to the radio, and another, on your device, operates it
over the network. Link705 only wraps that bridge in an appliance that is
easy to carry and look after.

Thank you, Luis, for the great work and for making it available to the
amateur radio community. Please support his project:
[qft8.com](https://qft8.com) · [github.com/lquesada/qFT8](https://github.com/lquesada/qFT8).

> **qFT8 is not part of this repository or of the Link705 image.** It is
> Luis's work, all rights reserved. The card downloads it, from qFT8's own
> releases, only when you press **Install** on its qFT8 page.

### XARA and Varanny, the modem and its launcher

The card's Winlink modem is built on two free programs, both under the MIT
licence, whose licence texts are kept in the card's files and in this
repository (`deploy/licenses/`):

- [**XARA**](third_party/xara/README.md) (XaraNext 1.3.0, MIT, Copyright
  (c) 2026 x0rro): a VARA-compatible modem written in Rust. XARA is currently
  maintained by NR5P: [NR5P/xara](https://github.com/NR5P/xara).
- [**Varanny**](https://github.com/islandmagic/varanny) 0.3.5, by Island Magic
  Co. (MIT): the launcher RadioMail talks to. This repository does not carry
  its source: the build fetches one fixed commit of Varanny's own repository
  (named in [`deploy/varanny.source`](deploy/varanny.source)) and compiles it.

### TCIBridge, by Chris Olson, AC9KH

The second TCI server the card can run (a beta, chosen on the TCI tab) is
**TCIBridge** by Chris Olson, AC9KH (BSD 3-Clause): a TCI server over Hamlib.
The card runs a build of his 1.0.6 with a few lines added for the card,
together with the card's Hamlib, which has the TX-500MP. Thank you, Chris.

> **TCIBridge comes with the card's software since 1.5-beta10.** It is Chris's
> work, under the BSD 3-Clause licence. The card's build compiles it from
> [AC8L/TCIBridge](https://github.com/AC8L/TCIBridge), branch `link705`, at the
> commit named in `deploy/tcibridge.source`; its source is not in this
> repository.

### Inspired by DigiPi

The way the image works is modelled on [**DigiPi**](https://digipi.org) by
KM6LYW Radio, a lovely Raspberry Pi data-mode hotspot. Link705 borrows its
philosophy:

| | |
|---|---|
| **Read-only file system** | After its first boot the card runs read-only, with logs and working files in memory. Pulling the power is safe, and the SD card is not worn out by constant writes. `sudo remount` makes it writable until the next reboot. |
| **Its own Wi-Fi network out of the box** | On a fresh start with no known network nearby, the card becomes the access point **`Link-705`**, so it works in a field with no infrastructure at all. |
| **Web UI for management** | Everything is done from a browser on any phone, tablet or computer: no SSH, no Mac, no command line needed. |

## Quick start

**You need:** a Raspberry Pi Zero 2 W, a microSD card (8 GB or more), a
USB OTG adapter, the radio's USB cable, and qFT8 on your iPhone, iPad or other device.

There are three ways to get a Link705 card. The first is the easiest.

| | Way | You need |
|---|---|---|
| **A** | [Flash the ready image](#a-flash-the-ready-image) | Raspberry Pi Imager |
| **B** | [Install on your own Raspberry Pi OS card](#b-install-on-your-own-raspberry-pi-os-card) | A card with Raspberry Pi OS Lite (64-bit) and SSH |
| **C** | [Build the image yourself](#c-build-the-image-yourself) | Docker |

No card? Link705 also runs as a program [on a Linux computer](#on-a-linux-computer-experimental).

### A. Flash the ready image

1. **Download** `link705-<version>.img.xz` from the latest
   [release](https://github.com/AC8L/Link705/releases). It is the only image
   there and already contains Raspberry Pi OS: nothing else to download.
2. **Flash** it with [Raspberry Pi Imager](https://www.raspberrypi.com/software/):
   *Choose device → Raspberry Pi Zero 2 W*, *Choose OS → Use custom*, pick the
   downloaded file, then your SD card. Raspberry Pi Imager 2 offers no OS
   customisation for a custom image, and none is needed: the card starts with
   its own Wi-Fi network and with SSH off (see
   [Logging in](#logging-in-ssh)), and you add your home Wi-Fi network from
   the card's Wi-Fi page. The image's Wi-Fi country is `US`; for another
   country, [build the image yourself](#c-build-the-image-yourself) with
   `--wifi-country`.
3. **Boot** the Pi with the radio plugged into its USB port. The first boot
   takes a few minutes: the card grows to fill the SD card, makes itself
   read-only and **restarts once by itself**.
4. Carry on with [First use](#first-use).

### B. Install on your own Raspberry Pi OS card

1. Flash **Raspberry Pi OS Lite (64-bit)** with Raspberry Pi Imager. In its
   OS customisation set a user, your Wi-Fi network, **SSH** and a host name.
2. Boot the Pi, log in over SSH (`ssh <user>@<host name>.local`), and run this
   one line:

   ```sh
   curl -fsSL https://raw.githubusercontent.com/AC8L/Link705/main/install.sh | sudo bash
   ```

   Or, if you prefer to see what you run, clone the repository and run the
   installer from inside it:

   ```sh
   sudo apt-get install -y git
   git clone https://github.com/AC8L/Link705.git
   cd Link705
   sudo ./install.sh
   ```

   Link705 itself comes from this git repository: the clone the installer is
   run from, or a fresh clone of `main`. The installer builds Link705's
   programs on the Pi, which takes a few minutes on a Pi Zero 2 W the first
   time. It builds them with one exact version of Go, which this repository
   names. If the Pi does not have that version, the installer first downloads
   it from go.dev, checks it against the SHA-256 kept in this repository, and
   puts it in `/usr/local/go`, in place of another Go that is there.
   Then it sets up the card: packages, users, the web pages, the card's own
   network and the read-only file system. It is safe to run again: the same
   one line **updates** a Link705 card and keeps its settings; a card that
   is already read-only is writable for the run and read-only again after.
   Hamlib, XARA, Varanny, TCIBridge and a second Hamlib (for Hamlib Streaming)
   are built on the Pi too, each from a source fixed in this repository: no published program of them is downloaded. For that
   the installer adds Debian's compilers (C and Rust) and build tools, about
   920 MB, which stay installed. On a Pi with little memory, such as the Pi
   Zero 2 W, it uses a swap file of 1 GB while it builds. After the builds it
   overwrites that file with zeros and removes it, which takes some time too.
   The first run needs 3.8 GB free on such a card; with less, the installer
   says so and stops before it installs Go and the compilers. The first run
   is long on a Pi Zero 2 W, and for much of it nothing is printed. Let it
   work: a second run started meanwhile is refused. What was built is kept on
   the card, and a later run builds only what has changed. If a build fails,
   the installer stops and the card's Link705 stays as it was.
3. `sudo reboot`. The card comes back read-only.
   - **Set up over Wi-Fi** (the usual way): the installer sets the card to
     Wi-Fi Client, so it stays on that network. It answers at
     `link705.local`, or at `<bridge name>.local` once the bridge has a
     name, not at the host name set in Imager (that stays only the name the
     card gives your router).
   - **Set up over a cable**, with no Wi-Fi joined: it comes back as an
     Access Point, its own network `Link-705`.

   The switch on the card's Wi-Fi page changes between the two. Carry on
   with [First use](#first-use).

### C. Build the image yourself

All it takes is [Docker](https://docs.docker.com/get-docker/) and git, on
macOS or Linux. One line:

```sh
git clone https://github.com/AC8L/Link705.git && cd Link705 && ./image/docker-build.sh
```

The image lands in `dist/` as `link705-<version>.img.xz`;
flash it as in [A](#a-flash-the-ready-image). The build downloads the stock
**Raspberry Pi OS Lite (64-bit)** image from raspberrypi.com, checks it against
the SHA-256 pinned in [`image/base-image.conf`](image/base-image.conf),
builds the Go programs, both Hamlibs, XARA, Varanny and TCIBridge from source,
and runs the
card's own installer,
[`scripts/install-card.sh`](scripts/install-card.sh), inside the image.
On an arm64 machine (Apple Silicon Mac, Raspberry Pi 4/5) it takes a few
minutes; on x86-64 the script sets up emulation and it takes longer.

Options pass through to the builder, for example a different Wi-Fi country
(the default is `US`):

```sh
./image/docker-build.sh --wifi-country DE
```

On a Linux machine you can also run the builder directly: `make build`, then
`sudo image/build-image.sh`. `make build` needs Go and Docker: both Hamlibs,
XARA, Varanny and TCIBridge are built in containers. The builder's options are described at
the top of [`image/build-image.sh`](image/build-image.sh).

### First use

1. **Join the card's Wi-Fi** on your device: network **`Link-705`**, password
   **`abcdefgh`**. (A card from the image is always this Access Point. A
   card set up with `install.sh` over Wi-Fi stays on that network, and any
   card joins yours once you have moved the switch on its Wi-Fi page to
   Wi-Fi Client and saved. Find it there at `http://link705.local`, by its
   address in your router, or, once you have seen it, by the name on its
   Main page, and open that in place of `10.42.0.1` below.)
2. **Open `http://10.42.0.1`**, the card's pages.
   - On the **Wi-Fi** page, change the card's network password first: the
     shipped one is public.
   - On the **qFT8** page, press **Install**.
   - On the **Main** page, switch the **qFT8 Bridge** on. The page shows the
     bridge's name and password.
3. **In qFT8 on your device:** *Settings → Device configuration → Radio
   connection → qFT8 bridge*, pick the bridge by its name, enter its password,
   then choose your radio's type, its port and its sound device. 73 and enjoy!

### Updating a card

From version 1.3 the card updates itself from the latest release. Updates
are off on a fresh card: switch **Updates** on at the bottom of the Main page
(the last row). The **Update** tab then appears, and the
version at the foot of every page links to it. Switched off, the tab is gone
and the card looks nothing up. The Update tab shows the card's version and
the latest release. Press **Update to X.Y** and confirm once. The card puts the radio in standby, downloads the release's
update file, checks it against the release's `SHA256SUMS`, installs it and
restarts. Your settings stay: Wi-Fi, qFT8, the bridge password, Tailscale,
the radio and the mode. A power cut during the install is finished at the next boot.

If the TCI tab was on **Automatic** before 1.5-beta4: the card no longer looks
for a radio at every switch-on. The update saves the radio that is in the
card's settings; with none there, the card looks for one when TCI, Varanny or
Hamlib Streaming is switched on, until one is saved. After changing radios, press **Detect** on the
[Radio tab](#the-radio-for-tci-and-varanny), or choose the new one there and
press **Save & Apply Settings**.

- Only newer releases are offered. To go back, flash an older image.
- Betas (versions such as `1.3-beta2`, marked pre-release on the release page)
  are offered while the **Betas** switch on the Update tab is on. It is off on
  a card on a release and on on a card on a beta, until you change it. With
  it on, the card is offered the newest beta or release; with it off, the
  newest release only. Switching Betas off on a beta card does not take it
  back: it is offered the next release that is newer than its beta.
- A release built on another Raspberry Pi OS than the card's says it needs a
  fresh flash.
- A card on 1.2 or older has no Update tab: flash the new image once, or run
  the one-line installer over SSH (see
  [B](#b-install-on-your-own-raspberry-pi-os-card)).
- A card set up with the one-line installer updates with the installer:
  `curl -fsSL https://raw.githubusercontent.com/AC8L/Link705/main/install.sh | sudo bash`
  It builds from source again only what has changed since its last run on the
  card, both Hamlibs, XARA, Varanny and TCIBridge included. The first run that
  builds them is long on a Pi Zero 2 W and needs 3.8 GB free on the card.

### Remote operation with Tailscale

Tailscale is a VPN: it puts your devices into one private network of their
own, wherever they are. It is optional, and a card that never switches it
on works exactly as described above.

**What the mark means.** Tailscale on the card, in version 1.1, ran on a real card at the bench on 2026-12-13: installed, joined, switched off and on, rebooted, updated from its page, and used with qFT8 through Tailscale for an FT8 contact. What no card has shown yet is marked [to be confirmed on the bench]; a mark covers the sentence it ends.

**You need:** a Tailscale account, Tailscale on the device that runs qFT8
(in the same Tailscale network as the card), qFT8 3.45 or later on the
card (install or update it on the card's qFT8 page; with an older qFT8
Tailscale still works, but the bridge keeps listening on the Wi-Fi), and for
the setup a card on a Wi-Fi network with internet. The card's own network, `Link-705`,
has no internet, and Tailscale does not run on it.

**What it does:**

- On the Main page, switch **Tailscale** on. A **Tailscale** page appears.
  There, press **Install**, then **Connect**: the page shows a link; open it
  on your phone or computer and sign in to Tailscale. The card joins your
  network, and the page shows its full name in Tailscale (for example
  `link705.example.ts.net`) and its Tailscale address.
- While Tailscale is connected, the bridge listens on the card's Tailscale
  address only. A device on the same Wi-Fi that is not in your Tailscale
  network can no longer use the radio. The Main page then shows the card's
  Tailscale name and address: in qFT8, type either by hand, because qFT8
  does not find the bridge by itself through Tailscale.
- With Tailscale switched off, or while it is not connected, the bridge
  listens on the Wi-Fi as before. That includes the internet going away
  while the Wi-Fi stays: about 2½ minutes later the bridge restarts once
  onto the Wi-Fi, and about a minute after the internet is back it restarts
  once more onto Tailscale, which cuts off a qFT8 that was using it on the
  Wi-Fi.
- **With Tailscale switched off the card runs no packet filter and performs
  as 1.0.** Version 1.0's performance is confirmed in the field. So while
  the switch on the Main page is off (Tailscale never installed, or switched
  off), the card holds none of its rules and none of what Tailscale leaves
  behind; at the bench a card with Tailscale never switched on worked the
  radio exactly as 1.0 does. On a card that has joined, switching Tailscale
  off ends every SSH session and stops SSH; it starts again when Tailscale
  is switched on.
- **With Tailscale switched on the card works harder.** At the bench, with
  qFT8 connected through Tailscale, the card used about 40 to 48 % of one
  of its four processor cores, against about 20 % without Tailscale, and
  the radio worked. Through Tailscale a Wi-Fi link that stalls for more
  than 1½ seconds ends qFT8's session, where the same stall on the plain
  Wi-Fi only loses a little sound.

**What you give up, and why. Read this before you press Connect:**

- **The card joins a Tailscale network once.** The pages have no login, so
  anyone on the card's Wi-Fi could use a button that signs the card out or
  moves it to another network. There is none. Only a **factory reset** takes
  the card out of its Tailscale network.
- **Tailscale stays on the card once it is installed.** Its page updates
  it, and the switch on the Main page switches it off: the card is then
  reached on the Wi-Fi as before, at `http://<bridge name>.local` (the
  bridge's name with `.local`), and SSH is stopped until Tailscale is
  switched on again.
  No page removes Tailscale: only a factory reset takes it off the card.
- **From the join on, SSH answers on the card's Tailscale address only**,
  and only while Tailscale is connected: not on the Wi-Fi, and not with
  Tailscale switched off; on the card's own network it does not answer
  either [to be confirmed on the bench]. The card
  keeps Tailscale's sign-in, and SSH on the Wi-Fi could be used to take it.
  Only a factory reset undoes this, and it removes everything of Tailscale
  from the card. It holds for a card set up with `install.sh` too.
- **The card adds one firewall rule of its own** at the join: whatever is
  sent to its Tailscale address and does not come through Tailscale is
  dropped, so a device on the same Wi-Fi cannot reach the bridge or SSH
  there by a detour [to be confirmed on the bench]. It is in force while
  Tailscale is switched on, and
  switching Tailscale off takes it out. Only a factory reset removes it for
  good [to be confirmed on the bench].
- **And a second one for SSH:** whatever is sent to SSH's ports and does
  not come through Tailscale is dropped. The rule is loaded before SSH
  starts and, while Tailscale is switched on, looked at by the card every
  few seconds. An SSH session open from the Wi-Fi stops answering at the
  join, and SSH does not start until this rule is in place. Switching
  Tailscale off stops SSH first and takes the rule out only once SSH is
  stopped. Only a factory reset removes it for good [to be confirmed on the bench].
- **While the card is connected to Tailscale, its pages answer through
  Tailscale only.** A device on the same Wi-Fi that is not in your Tailscale
  network gets no answer from them. Open them from a device in your
  Tailscale network, by the card's name there (for example
  `http://link705/`) or its Tailscale address; your Tailscale app shows
  both. The page you watch the sign-in on stops answering from the Wi-Fi
  when the card joins. Every device in your Tailscale network can open the
  pages, with no login.
- **Without Tailscale the pages come back on the Wi-Fi by themselves:** at
  once when Tailscale is switched off, and within a few minutes in the
  other cases below. The card is made for use
  in the field, so whenever it cannot be reached through Tailscale the
  pages answer on the Wi-Fi as before, at `http://<bridge name>.local`:
  when the card is its own network `Link-705`, when Tailscale is switched
  off or stopped, when its sign-in is no longer valid, and when the internet
  is gone while the Wi-Fi is still there (about 2½ minutes after the
  internet goes; through Tailscale only again about a minute after it is
  back). When the card is in doubt, the pages answer on the Wi-Fi too: the
  rule lasts 30 seconds and the card renews it only while it is sure. Two
  limits: whoever can take the card's internet away (the Wi-Fi's owner, or
  anyone who switches its router off so that the card becomes `Link-705`)
  gets the pages on the Wi-Fi again after a few minutes, and the pages have
  no login either way; and root on the card can remove the rule by hand,
  which the card puts back within seconds. SSH is never part of this: it
  stays reached through Tailscale or not at all. For the card as `Link-705`
  and for a sign-in that is no longer valid this is [to be confirmed on the bench].
- In Tailscale's console, switch key expiry off for the card, or it drops out
  of your network after 180 days, and only a factory reset brings it back.
  This is the last step of the join: the Tailscale page asks for it, and
  its row **Key expiry** says "off" once it is done. While it is not, the
  row says "on" with the date [to be confirmed on the bench].

A card whose SSH also listens elsewhere (this can happen on a card set up
with `install.sh` whose SSH is configured differently; a card from the image
does not meet it) joins all the same: the second rule drops SSH that does
not come through Tailscale. If the card cannot set up its rules or write
SSH's lock, it does not join, and the Tailscale page says why [to be confirmed on the bench].
[`docs/pi-setup.md`](docs/pi-setup.md) has the steps and the reasons.

### Logging in (SSH)

You never need to log in to use the card: everything is on its web pages.

A card flashed from the image (way A or C) starts with **SSH off**, and its
login, `pi`, has no password: nobody can log in. For tinkering, use the
**SSH login** box on the card's **SSH** page (the last tab):

- **Generate** makes a password for `pi`, switches SSH on and shows the
  password **once**. Write it down: the card keeps only its hash and cannot
  show it again.
- **Switch SSH off** and **Switch SSH on** stop SSH and bring it back. The
  password stays the same.

```sh
ssh pi@10.42.0.1            # on the card's own network, Link-705
ssh pi@<card's name>.local  # on another network: the address shown on the Main page
```

> [!IMPORTANT]
> **The password is generated only once.** The card's pages are open to
> anyone on its network, so a button that made a new password would hand
> them a login. If you forget the password, do a **factory reset** on the
> Main page: it switches SSH off again and brings "Generate" back on the SSH
> page, and it also removes what `pi` kept: its files, its SSH keys and sudo
> rules added by hand, and the card gets new SSH host keys, as after a flash
> [to be confirmed on the bench].

`pi` can use `sudo`, with the same password. The card is read-only:
`sudo remount` makes it writable until the next reboot.

Once the card has joined Tailscale (see above), SSH answers on its Tailscale
address only: while SSH is on, use `ssh pi@<the card's Tailscale address>`
from a device in your Tailscale network. Only a factory reset changes that.

A card set up with `install.sh` (way B) keeps the login and the SSH access
you gave it, and has no SSH page until it joins Tailscale [to be confirmed
on the bench]. A card flashed from an image up to 1.0-Beta2 had SSH on with
a public password (`pi` / `raspberry`): once it is brought up to date, its
Main page says so in one line, with a link to the SSH page [to be confirmed
on the bench]; press "Generate" there for a password of the card's own, or
"Switch SSH off".

> [!WARNING]
> **Lab599 TX-500MP owners:** choose radio type **Lab599 TX-500MP** in qFT8
> (it selects DIG itself), and **never select a CW mode in qFT8**: with this
> setup the radio then transmits continuously. See
> [`docs/pi-setup.md`](docs/pi-setup.md), "Client settings".

## On a Linux computer (experimental)

These packages are experimental. The Link705 card on a Raspberry Pi Zero 2 W is the only fully tested way to run Link705 so far. That card is made from the ready image, or by a manual build on your own Raspberry Pi OS card with `install.sh`.

If the radio stands beside a computer, Link705 can run there: its pages, the
[TCI Server](#tci-server) and [Varanny](#winlink-with-radiomail-varanny-and-xara),
without a card. Download one file from the
[releases](https://github.com/AC8L/Link705/releases), install it, and open
`http://localhost:8705` on that computer.

| Your computer | File |
|---|---|
| Raspberry Pi OS or Debian, 12 or 13, on a Pi (64-bit) | `link705-<version>-linux-arm64.deb` |
| Debian 12 or 13, or Ubuntu 24.04, on a PC | `link705-<version>-linux-amd64.deb` |
| Another 64-bit Linux, as new as Ubuntu 22.04 or Debian 12 | `link705-<version>-linux-aarch64.AppImage` or `-x86_64.AppImage` |

A beta can come without some of these files: the release's own page lists the ones it has.

The qFT8 bridge, TCIBridge, the Digirig Zero hat, GPS, and the Wi-Fi, SSH,
Tailscale and Update pages are only on a card. No package has been tried on a radio yet. How to
install, upgrade and remove each one: [Packages](docs/packages.md).

**On a Raspberry Pi there are three ways:**

| | For | What it does to the Pi |
|---|---|---|
| [Image](#a-flash-the-ready-image) | a Pi that is only Link705 | everything, from a fresh card; read-only |
| [`install.sh`](#b-install-on-your-own-raspberry-pi-os-card) | the same, from an existing Raspberry Pi OS Lite | takes the Pi over: network, sound, read-only disk |
| [deb](docs/packages.md#deb) | a Pi that does other things too | adds one program, one service and a system user of its own; `apt` installs what they need |

## Digirig Zero hat

The image carries the drivers for the
**[Digirig Zero](https://digirig.net/product/digirig-zero/)**, a Raspberry Pi hat
from [Digirig](https://digirig.net) with a sound card and two serial ports
for two radios (Radio A and Radio B). Link705's
support for it was built and tested on an early prototype (Rev 0.1),
**generously donated by Denis, K0TX, of [Digirig](https://digirig.net)**.
Thank you, Denis! It was also tested with an early release Digirig Zero, v0.2.

<table>
  <tr valign="top">
    <td align="center" width="50%"><a href="docs/screenshots/digirig-zero/hat-top.jpg"><img src="docs/screenshots/digirig-zero/hat-top.jpg" width="400" alt="The Digirig Zero prototype, Rev 0.1, from above: port A and port B, each with its eight DIP switches, a serial jack and an audio and PTT jack, the table of DIP settings printed between them, and the 13.8 V power socket"></a><br><sub>The prototype, Rev 0.1: port A and port B, each with its DIP switches</sub></td>
    <td align="center" width="50%"><a href="docs/screenshots/digirig-zero/hat-stack.jpg"><img src="docs/screenshots/digirig-zero/hat-stack.jpg" width="400" alt="The hat on a Raspberry Pi Zero 2 W, which sits on a UPS module with its battery"></a><br><sub>On a Raspberry Pi Zero 2 W, above a UPS module</sub></td>
  </tr>
  <tr valign="top">
    <td align="center"><a href="docs/screenshots/enclosure/hat-soldered-to-pi.jpg"><img src="docs/screenshots/enclosure/hat-soldered-to-pi.jpg" width="400" alt="A Digirig Zero soldered to the header pins of a Raspberry Pi Zero 2 W, seen from the header's side, with brass standoffs between the two boards and on top of the hat"></a><br><sub>Soldered to a Raspberry Pi Zero 2 W, for the <a href="#type-a-digirig-zero-and-gps">enclosure</a></sub></td>
    <td align="center"><a href="docs/screenshots/digirig-zero/hat-at-work.jpg"><img src="docs/screenshots/digirig-zero/hat-at-work.jpg" width="400" alt="The hat with a radio's two cables plugged in and its green LED lit"></a><br><sub>Plugged in and running</sub></td>
  </tr>
</table>

### On the card

Fit the hat with the card switched off. The card finds it at boot; there is
nothing to switch on. A hat with a programmed EEPROM names its overlay, and
the firmware loads it. Production hats come with the EEPROM blank: the first
time the card starts with such a hat, it puts Digirig's own
`dtoverlay=digirig-zero` line into `config.txt` (as Digirig's installer
does) and **restarts once by itself**, which takes about a minute more; after
that it starts as usual. Take the hat off and the card takes the line out
again, with one more restart. It never restarts twice in a row for the hat.

The EEPROM stays blank, so it is the card's version that decides whether a
production hat is found:

| Version on the card | A hat with a blank EEPROM |
|---|---|
| 1.3.2 or later | Found by itself, with one extra restart the first time. |
| 1.3 or 1.3.1 | Not found (1.3.1 misses it on most cards). Switch Updates on at the bottom of the Main page (a freshly flashed card has them off) and update from the Update tab; the card then finds the hat. |
| 1.2 | Not found, and no Update tab: flash 1.3.2 or later. |
| 1.1 or earlier | Not found; no driver for the hat. Flash 1.3.2 or later. |

The line lives in `config.txt` on the SD card: flashing the card again, with
any image, removes it, and a 1.3.2 or later image puts it back at its first
boot. The card recognises the hat by its settings as they are at power-on: if
you flash the SD card again while the hat stays powered, unplug the power
once so the hat is found.

- **Sound page:** the hat is one box, *Digirig Zero (hat)*, with a row for
  Radio A and one for Radio B: the transmit level (the codec's Output 1) and
  the receive level (its Mic PGA) of each. Until you save them, they are set
  at every start to the card's defaults for the TX-500MP: transmit 75 %
  (−3 dB), receive 13 % (+3 dB), with the hat's DIP 8 OFF. A handheld wants
  much less transmit, about 28 % (−20 dB, Digirig's own default). Routing
  and cross-feed are kept as Digirig sets them, whatever is saved, so radio
  A and B stay apart.
- **The bridge** offers the hat's serial ports to qFT8: `/dev/ttySC0` for
  Radio A and `/dev/ttySC1` for Radio B. It leaves them closed until a
  client picks one. qFT8 opens the whole sound card: what it transmits goes
  out on both radios' sockets, and what it receives is the mix of both
  inputs. With one radio, leave the other port's sockets unplugged.
- **DIP switches for the TX-500MP** (Digirig's getting-started sheet):
  positions 1, 2 and 6 ON (the TX-500 mode), **position 7 OFF**, and
  position 8 OFF (the −20 dB input attenuator, which the default receive
  level expects). With 7
  ON, opening the serial port raises RTS and keys the radio, and Linux
  raises RTS at every open. qFT8 keys the TX-500 by CAT, so it needs 7 OFF.
  Set positions 1 to 6 only as Digirig's sheet lists: another combination
  can damage the hat.

On a card set up with `install.sh` (way B), install Digirig's own software
for the driver first; then run Link705's `install.sh`, which switches off
Digirig's mixer service (it writes to the card, which is read-only) and puts
the same defaults in force itself.

### Setting up qFT8

On your device, in qFT8's settings:

1. **Radio connection** (the gear next to *Radio configuration*): choose
   **qFT8 bridge**, pick the card under *Bridge*, and type the password from
   the card's Main page. Once it says *Connected*, choose the **radio port
   on the bridge**: `/dev/ttySC0` for Radio A, `/dev/ttySC1` for Radio B.
2. **Radio:** choose the radio by hand. For the TX-500MP that is **CAT:
   Lab599 TX-500MP**.
3. **Audio devices:** `DigirigZero [default]` for both the microphone and
   the audio output. qFT8 finds it by itself.
4. **Transmit level:** set it on the card's **Sound page**. qFT8's own
   transmit level does not reach the hat's codec.

<table>
  <tr>
    <th>Radio connection</th>
    <th>Radio and audio</th>
  </tr>
  <tr valign="top">
    <td align="center" width="50%"><a href="docs/screenshots/digirig-zero/qft8-bridge-port.png"><img src="docs/screenshots/digirig-zero/qft8-bridge-port.png" width="280" alt="qFT8's Radio connection: the qFT8 bridge, the card link705digirig1 with its address covered, its password, connected, and the radio port on the bridge /dev/ttySC1, named when the bridge was started"></a></td>
    <td align="center" width="50%"><a href="docs/screenshots/digirig-zero/qft8-radio-and-audio.png"><img src="docs/screenshots/digirig-zero/qft8-radio-and-audio.png" width="280" alt="qFT8's Settings: the radio chosen by hand, CAT: Lab599 TX-500MP, and the microphone and audio output DigirigZero [default], found automatically"></a></td>
  </tr>
</table>

The pictures come from the bench: the TX-500MP on Radio B (`/dev/ttySC1`),
with the hat's DIP 8 OFF.

## The radio for TCI and Varanny

The TCI Server, Varanny and Hamlib Streaming serve one radio, and you tell the
card which once, on the **Radio** tab. The tab is shown while TCI, Varanny or
Hamlib Streaming is on or has failed. The qFT8 Bridge does not use it: there the radio is chosen in qFT8.
The tab has the fields of [TCIBridge](#tcibridge-beta)'s own page, under the
same names.

**Rig Status**, at the top, says whether the radio answers, and is read again
every two seconds: **Connected (Lab599 TX-500MP)** while it does,
**Disconnected from rig** while it does not (switched off, unplugged, or no
radio that can be served), **Starting...** until the TCI Server has asked it.
Varanny talks to the radio only while a program's session runs; between
sessions the line says **Idle** with the radio's name. With Hamlib Streaming it
says **Starting...** until the radio has first been asked, then **Connected
(Lab599 TX-500MP)** or **Disconnected from rig**. With TCIBridge as the
TCI server the line is TCIBridge's own.

| Field | What to choose |
|---|---|
| **Filter Radio Models** | Type part of a maker's or a radio's name, for example `IC-7300`: the list below then holds only the models with it. |
| **Transceiver Model (Hamlib)** | Your radio, from Hamlib's list. |
| **Serial / CAT Port** | The radio's CAT port, by its whole name: a USB serial port, or Radio A or Radio B of the [Digirig Zero hat](#digirig-zero-hat) (`/run/link705-tci/ports/Digirig_Zero-Radio_B`). |
| **CAT Baud Rate** | The speed the radio's CAT port is set to. |
| **PTT Method** | How the radio is keyed: **CAT Command (RIG)**, **RTS Line**, **DTR Line** or **VOX / None**. The Lab599 radios are always keyed by CAT. |
| **USB Audio Interface** | The radio's sound card, by its name and its ALSA device. The hat's is `DigirigZero (plughw:DigirigZero,0)`; it goes only with Radio A or Radio B. |

**Save & Apply Settings** keeps the five settings on the card and restarts
the service that is on. The card's own TCI server, Varanny and
[TCIBridge](#tcibridge-beta) all use them.

**Detect** looks for the radio and saves it for you. It recognises two radios,
the Lab599 TX-500MP and the QRP Labs QMX+ (Hamlib's list calls it
`QRPLabs QMX`). It looks at the USB ports first, then at Radio A and Radio B
of the hat, and saves the first radio it recognises. On a USB port it takes a
radio only with a sound card beside it, its own or one on the same USB hub.
When it recognises none, nothing is changed. The GPS's ports are never opened.
A program using the radio is cut off while Detect runs.

With no radio saved, switching TCI, Varanny or Hamlib Streaming on runs this
search once. With
a radio saved, the card opens no other port to look for one: a saved radio
that is unplugged is waited for. After changing radios, press **Detect** or
choose the new one and **Save & Apply Settings**.

**What has been tried.** Any radio that Hamlib controls over a serial port can
be chosen. Only the TX-500MP and the QMX+ have been on the bench: the TX-500MP
also with the Radio tab, in receive only; the QMX+ only before the tab existed,
with Debian's Hamlib, which the card used then. Other radios are untested. So
is keying by RTS, DTR or VOX, on any radio. The TX-500MP is driven by the
card's own driver, in its DIG mode. Any other radio gets Hamlib's `PKTUSB`
(and `PKTLSB`) as its digital mode; the QMX+ gets its own. Use a dummy load
the first time.

**Hardware handshake is off.** The card runs Hamlib without hardware handshake
and holds RTS and DTR off, except the line chosen as PTT Method. A radio whose
CAT waits for RTS (Yaesu's "CAT RTS" menu item, on by default on several) must
have that switched off in the radio's own menu. This has not been tried on
such a radio.

**DIP switch 7 on the Digirig Zero hat.** With DIP 7 ON, RTS keys the radio.
The card holds RTS and DTR off on a radio's port, but for the one line you
chose as PTT Method, and a short RTS pulse at the moment a port is opened is
possible. Keep DIP 7 OFF unless you need RTS keying, and use a dummy load the
first time you press Detect, switch TCI, Varanny or Hamlib Streaming on, or
save a radio on the hat.

## TCI Server

The card can also serve one radio over **TCI** (Expert Electronics'
Transceiver Control Interface), for JTDX, WSJT-X Improved, MSHV and other
programs that speak it. The program on your computer gets the radio's
frequency, mode, transmit and audio over the network, with nothing to install
but the program itself. The TCI Server and the qFT8 Bridge use the same radio
and sound card, so only one of them runs at a time: switching one on
switches the other off.

1. Plug the radio into the card: its CAT port and its sound card. A USB
   radio goes into a USB port; a radio with cables, such as the TX-500MP, can
   go on the Digirig Zero hat's Radio A or Radio B.
2. On the **Main** page, switch the **TCI Server** on. With no radio saved,
   the card looks for one (see [The radio for TCI and
   Varanny](#the-radio-for-tci-and-varanny)). For another radio, or if none is
   found, set it on the **Radio** tab and press **Save & Apply Settings**.
   The Main page's row
   says where the program connects: `<card name>.local:40001`.
3. In the program: JTDX, for example, has *Settings → Radio → Rig: TCI Client
   RX1*, server `link705.local:40001`, PTT method CAT.

While TCI is on, the card also announces the server on the network (Bonjour,
service type `_tci._tcp`, as "Link705 on <card name>"), the way radios with a
TCI server of their own do. A program that looks for TCI servers finds the
card by itself; in any other, type the address as above. The server tells the
program the card's own name, `link705` or `link705-<card name>`, and
RadioMail 2.1.1 lists the card under that name.

A few things to know:

- **TCI has no password and no encryption.** Anyone who can reach the card's
  port can key your transmitter. The server answers on every network the
  card is on, Tailscale included, also while Tailscale is in force: it does
  not move to Tailscale alone, as the pages and the qFT8 bridge do. It
  refuses a client whose address is not on one of the card's own networks
  (Wi-Fi, its Access Point), a private address or a Tailscale address.
- **One program at a time.** A second program from another computer is
  refused while one is connected. The same computer connecting again takes
  over, as JTDX does when its settings are saved.
- **CW is never offered**, and the radio is returned to receive when the
  program goes away, when its audio stops for a second, after 3 minutes of
  transmitting, and whenever the server stops or restarts.
- **How the radio is keyed** is the Radio tab's **PTT Method**; the Lab599
  radios are always keyed by CAT, whatever it says. The other choices, RTS,
  DTR and VOX, are untested. With **VOX / None** the card cannot key or unkey
  the radio: it plays the transmit audio and the radio's own VOX does the
  rest, so what is said above about returning to receive is then up to the
  radio.
- **On a Mac,** a program blocked by *Privacy & Security → Local Network*
  cannot reach the card, and JTDX then says "TCI websocket error: Network".
  Allow it there. If it is allowed and still blocked, the app may be signed
  under another name than its bundle's (JTDX 2.2.159 is): sign it again with
  `codesign --force --deep --sign - --identifier tech.jtdx /Applications/jtdx.app`,
  start it, and allow it once more.
- The Digirig Zero hat's Radios A and B share one stereo sound card: Radio A
  is its left channel and Radio B its right. The side follows the port chosen.

### TCIBridge (beta)

From 1.5 the **TCI** tab has a first box, **Choose TCI server**, with a
second TCI server beside the card's own:
[**TCIBridge**](#tcibridge-by-chris-olson-ac9kh) by Chris Olson, AC9KH. It
is a beta: on the bench it has served a TX-500MP on the Digirig Zero hat.

1. Switch **TCI Server** on (Main page) and open the **TCI** tab.
2. Choose **TCIBridge (beta)** and press **Save**. TCI restarts with it.
3. TCIBridge serves the radio saved on the card. Set it on the **Radio** tab.
   The TX-500MP is in the list as `Lab599 TX-500MP`.
4. In your program the TCI server is the same as before:
   `<card name>.local:40001`.

With no radio saved, TCIBridge starts with settings that name none, and the
card does not take those for a radio.
**Link705** and **Save** in the first box go back to the card's own server,
and the saved radio stays. A factory reset goes back to the card's own server
and removes the saved radio.

How the card runs it:

- **CW is refused**, for every radio, and the radio is returned to receive
  after 3 minutes of transmitting, when the program that keyed it goes away,
  and whenever the server stops.
- **For the TX-500 and TX-500MP** only frequency, mode and transmit are
  passed to the radio, and for the TX-500MP its receive filter, read and
  chosen by number (TCI's `rx_filter_band`, in DIG and USB). The radio is
  always keyed over CAT, whatever PTT method the Radio tab shows. The
  TX-500MP is put in DIG each time TCIBridge starts, the mode TCIBridge names
  until a program sets another.
- **RTS and DTR are held off** on the radio's port, but for the one line
  chosen as PTT (other radios only).
- **Radio A and Radio B** each get their own side of the hat's sound card.
- **The Sound page's levels stay** as you set them: TCIBridge does not
  change them.
- **Its TCI port answers on every network the card is on, Tailscale included,
  with no password.** A page TCIBridge keeps for the card's own use answers
  the card itself only.
  The card's own server refuses
  clients from outside the card's own networks, private addresses and
  Tailscale addresses. Use TCIBridge on a network you trust.
- TCIBridge runs with the card's Hamlib.
- A newer build of TCIBridge comes with a card update.

## Winlink with RadioMail: Varanny and XARA

The card can be a Winlink modem for **RadioMail 2**. RadioMail looks for a
VARA modem on the network, asks the card to start it, and then tunes and keys
the radio through the card. On the card the modem is **XARA** (a VARA-compatible
modem that runs natively, so no Wine is needed) and the program that starts it
for RadioMail is **Varanny**. Varanny, the TCI Server and the qFT8 Bridge use
the same radio and sound card, so only one of them runs at a time: switching
one on switches the others off.

1. Plug the radio into the card: a USB radio into a USB port, or a radio with
   cables, such as the TX-500MP, on the Digirig Zero hat's Radio A or Radio B.
   The TX-500MP is the radio on the bench. The QMX+ has a profile on the card,
   but nobody has tried it with XARA on the card. Its profile gives XARA a
   transmit level of 4 dB: with the same XARA on a Mac the QMX+ needed that
   for full power [to be confirmed on the bench].
2. On the **Main** page, switch **Varanny** on. With no radio saved, the card
   looks for one; otherwise it serves the saved one. Set or change it on the
   **Radio** tab (see [The radio for TCI and
   Varanny](#the-radio-for-tci-and-varanny)).
3. Open the **Varanny** tab and enter your callsign, then **Save**. Varanny
   starts once there is a callsign and a radio; until then the Main page's row
   says which is missing.
4. In RadioMail, choose the modem the Main page's row names (`<card name> HF`,
   for example `link705 HF`). The card announces the modem on the network by
   Bonjour, which is how RadioMail finds one. If RadioMail does not show the
   modem, the **Varanny** tab gives the addresses to type.

RadioMail starts the modem when it connects and stops it when it is done. The
card then returns the radio to receive.

The **Varanny** tab is shown while Varanny is on or has failed. It lists what
the card serves: the radio, the modem (its address and its two ports, 8300 and
8301), Varanny itself (port 8273) and rig control (port 4532, Hamlib's network
protocol), and the callsign field. The radio is the one saved on the **Radio**
tab, the same as for the TCI Server.

**The callsign.** The modem identifies with it. Lower case is made capitals;
what is stored is 3 to 7 letters and digits with at least one of each, and an
optional `-SSID` of 1 to 15 (`AC8L`, `AC8L-7`), and never `N0CALL`. Anything
else is refused and nothing is stored. Saving a new one restarts a running
Varanny.

**What the card does.** The modem and RadioMail reach the radio only through
the card's own rig control. For every radio it lets go of the key after 60
seconds; it unkeys the radio when the program that keyed it goes away; it
refuses CW and CW-R and makes every other mode a client sets the radio's
digital mode; and it refuses clients from outside the local, private,
link-local and Tailscale addresses.

- **The TX-500MP** is driven by the card's own driver, not through Hamlib.
- **Every other radio** has Hamlib's `rigctld` behind the card's rig control,
  reachable from the card only. Its digital mode is Hamlib's `PKTUSB`, unless
  the card has a profile for the radio that names another: RadioMail sets
  `PKTUSB`, in which the QMX+ gave no decodable signal on the bench, and the
  card makes that the QMX+'s own digital mode (Hamlib's `PKTLSB`). The QMX+
  itself has not been tried with XARA on the card yet [to be confirmed on the
  bench]. It stays in its digital mode after a session.
- **Keying** follows the Radio tab's **PTT Method**, as under
  [TCI Server](#tci-server): the Lab599 radios by CAT always; RTS, DTR and
  VOX are untested, and with **VOX / None** the card cannot key or unkey the
  radio.

For every radio, the card tells rig control to receive (`T 0`) whenever the
modem ends, for any reason, and returns the radio to receive at every stop
and start of Varanny. So the radio is returned to receive when RadioMail goes
away, when the Wi-Fi drops, when the modem or Varanny is stopped, and when the
switch is turned off; XARA itself also lets go of the key after 30 seconds.
The exception is a radio set to **VOX / None**: the card sends it nothing to
return it to receive, and only the radio's own VOX does that.

On the bench, with the TX-500MP on a dummy load, the radio was back in receive
after a stop in the middle of a call, after the client vanished, after XARA
was killed while keyed, and after the whole of Varanny was killed (that one
took about 3 seconds). The 60-second limit let go of the key after 60 seconds;
XARA's own 30 seconds were not tried there [to be confirmed on the bench].

A few things to know:

- **Varanny, the modem and rig control have no password.** Anyone on the same
  network can use the radio through them. Rig control refuses clients from
  outside the local, private, link-local and Tailscale addresses; Varanny and
  the modem listen on every address.
- **Not through Tailscale.** RadioMail finds the modem by Bonjour, which does
  not cross Tailscale, and Varanny cannot be told which address to listen on:
  while Tailscale is in force its ports still answer on the Wi-Fi.
- **HF only, one modem and one client at a time.** VARA FM is not offered. XARA's
  own web page, KISS and digipeating are not set up.
- **After giving the card another name, add it to RadioMail again** (Forget
  This Device, then Add Device). RadioMail keeps the address it was told when
  the device was added, `<card name>.local`, and does not find the card at the
  old one.
- **Two cards with Varanny on one network** need different names (the bridge
  name on the Main page).
- **RadioMail's Audio Input meter does not work** ("audio device '' not
  found"). It is only a meter: connecting does not use it. XARA's own page
  shows the levels and a waterfall while RadioMail is connected to the modem;
  its address is on the Varanny tab.
- **Dummy load first.** Use one the first time you connect. This has run with
  RadioMail 2 on a Mac and an iPhone and a TX-500MP, on a dummy load and then
  on the air (2026-12-21): RadioMail tuned the radio, a Winlink gateway
  answered, an email sent from the iPhone reached its recipient, and the old
  frequency was put back. Receiving a message over the air is still
  [to be confirmed on the bench].
- On the Digirig Zero hat, DIP switch 7 and the dummy load advice under
  [The radio for TCI and Varanny](#the-radio-for-tci-and-varanny) apply.

## Hamlib Streaming (Experimental)

Hamlib 5.0, which is not released yet, brings streams: audio carried beside the
CAT commands. It has none for the card's radios. **The sound card audio source
that gives them one, and the guard in `rigctld`, are this project's additions**,
on the branch
[`link705-stream`](https://github.com/AC8L/Hamlib/tree/link705-stream) of
AC8L/Hamlib; they are not part of Hamlib. With this mode on, the card runs
`rigctld` built from that branch, for the radio saved on the
[Radio tab](#the-radio-for-tci-and-varanny). The commit it is built from, named
in [`deploy/hamlib-stream.source`](deploy/hamlib-stream.source), holds Hamlib
pull requests [2484](https://github.com/Hamlib/Hamlib/pull/2484) (the sound card
source) and [2475](https://github.com/Hamlib/Hamlib/pull/2475) (`--announce`). A program then has the radio's CAT and audio through one connection to the card:
control over TCP, the audio over UDP. It is for trying Hamlib's streaming with
the card's radios before Hamlib 5.0 is released. **Receive has been tried on a
TX-500MP; transmitting through it has not been tried on a radio yet.**

1. Plug the radio into the card: a USB radio into a USB port, or a radio with
   cables, such as the TX-500MP, on the Digirig Zero hat's Radio A or Radio B.
2. On the **Main** page, switch **Hamlib Streaming (Experimental)** on. It
   switches the qFT8 Bridge, the TCI Server and Varanny off, and switching one
   of them on switches it off. With no radio saved, the card looks for one;
   otherwise it serves the saved one.
3. Open the **Hamlib** tab. It gives the address and port for your program.
   The port is 4532.

**What your program needs.** It has to be built from the same Hamlib commit as
the card's `rigctld`, because the protocol of the streams may still change. The
commit is the one in
[`deploy/hamlib-stream.source`](deploy/hamlib-stream.source). The program uses
Hamlib's model 2 (NET rigctl) with the card's address and port, for example
`192.168.1.50:4532`.

**In 1.5-beta8, give the program the card's IPv4 address, not its name.** With
the name (`link705.local`) a program on a Mac gets the CAT connection and no
audio: the name gives the computer an IPv6 address first, Hamlib asks for the
audio there, and the card's server takes the audio only from the address the
CAT connection came from, which was the IPv4 one. The card's Main page shows
its IPv4 address beside its name.

**Try it** with Hamlib's own test program, `rigstreamtest`. On your computer:

```
git clone https://github.com/AC8L/Hamlib.git
cd Hamlib
git checkout <the commit in deploy/hamlib-stream.source>
./bootstrap && ./configure && make
tests/rigstreamtest -m 2 -r 192.168.1.50:4532 --list-streams
tests/rigstreamtest -m 2 -r 192.168.1.50:4532 -t audio_rx -s 48000 -c 1 -d 10 -w receive.wav
```

The first command lists the streams the card offers, `audio_rx` and
`audio_tx`. The second records ten seconds of the radio's receive audio. Ask
for 48000 Hz (`-s 48000`), the card's only rate: without libsamplerate on your
computer the program's default of 24000 is refused. A server that
starts cleanly is no proof that it has audio, so look for the two streams in
the list.

**Finding the card.** While `rigctld` runs, it announces itself on the network
(Bonjour, its own `--announce`): service type `_rigctld._tcp`, as
"<radio's name> (<card name>)", with the TXT records `txtvers`, `protocol`,
`model` and `rig`, `streams` with a sound card, and `auth=password` with a
password.
`_rigctld._tcp` is not a name of Hamlib's own yet: it
follows an open proposal
([Hamlib issue 2474](https://github.com/Hamlib/Hamlib/issues/2474)) and may
change.

**Tailscale.** While Tailscale is in force, the server listens on the card's
Tailscale address only, as the qFT8 bridge does; otherwise it listens on every
address, also while Tailscale is switched on but not connected. The bridge does
the same, but it asks for a password and this server has none. When the mode
starts, after a boot for example, and the card cannot tell yet whether
Tailscale is in force, the server listens on every address until it can. When
the address changes, the server restarts, and connected programs are cut off.
A server that listens on the Tailscale address only is not announced on the
local network. The UDP ports of the streams are
open on every address in any case.

**The limits.**

- **No password and no encryption.** Anyone who can reach the port can use the
  radio and key your transmitter. Use it on a network you trust.
- **Audio at 48000 Hz only,** one channel, 16-bit, from the radio's sound card
  or the radio's side (Radio A or Radio B) of the Digirig Zero hat. No I/Q. One receive and one transmit
  stream at a time.
- **CW and CW-R are refused,** and so are commands that no control or
  streaming program needs, such as raw commands, memories and Morse.
- **The radio is returned to receive** when the connection of the program that
  keyed it ends, when a transmit stream goes silent and is closed, after
  3 minutes (the default) of transmitting, and when the server stops or
  restarts.
- **What the card cannot stop.** A CW mode chosen on the radio itself, or a
  VFO already in CW when a program switches to it. Whatever the radio does by
  itself, such as VOX, or a tuner function on a radio whose Hamlib driver has
  one. The TX-500MP's driver offers no tuner function and no VOX switch; VOX set
  on the radio itself still keys it. And the card takes the radio's driver at
  its word: it does not read the radio back to see that it is in receive.
- **If the server hangs.** The time limit and the return to receive when a
  connection ends are the work of the server, `rigctld`, itself. If it hangs
  while the radio is transmitting, nothing on the card ends the transmission by
  itself. If it crashes or is stopped, the card returns the radio to receive,
  then and again before the next start.
- With **PTT Method** set to **VOX / None** the card cannot key or unkey the
  radio.
- On the Digirig Zero hat, DIP switch 7 and the dummy load advice under
  [The radio for TCI and Varanny](#the-radio-for-tci-and-varanny) apply. Use a
  dummy load the first time.

## GPS and the time server

The card can read a GPS and use it for three things: its own clock, the
position that apps ask for, and, if you want, a time server for the
computers around it. Both are switches on the **Main** page: **GPS** and
**Time server**. Turning the time server on also turns GPS on, and turning
GPS off also turns the time server off. While GPS is on, a **GPS** tab shows
what the card uses, the time, and every source with its state (fix, no
signal, or no data).

### Which GPS the card finds

The card finds these by itself, and gives nothing else to the GPS program
(gpsd), so it never opens a port that may belong to a radio:

- **A u-blox USB receiver,** recognised by its USB vendor.
- **The QMX+'s second USB port** (see below).
- **A PA1010D** (the Adafruit or Pimoroni board) **on I2C:** bus 3 (GPIO 5
  and 6, pins 29 and 31) on every card, and bus 1 (pins 3 and 5) only on a
  card without the Digirig Zero hat. The card serves it to gpsd as the port
  `/dev/ttyGPS0` (bus 3) or `/dev/ttyGPS1` (bus 1).

The Pi's own serial pins (GPIO 14 and 15) are not a GPS source.

A port of any radio the card is set up with is never used as a GPS source,
and the QMX+'s CAT port (its first USB port) never is. A GPS on a serial port
the card cannot recognise can be chosen as **the GPS port** on the GPS tab.
The page refuses a radio's port there. A recognised GPS, or the chosen port,
plugged in while GPS is on is used at once, and gpsd lets go of a port as
soon as it is saved as a radio's port.

### The QMX+

The QMX+ can stream the NMEA of its own GPS to a second USB serial port.
In its menu, under *System config → GPS & Ser. Ports*, set:

- **USB serial ports:** 2
- **Stream GPS NMEA:** USB 2
- **Key from USB DTR:** anything but USB 2. gpsd raises DTR when it opens a
  port; with this set to USB 2 the QMX+ would transmit.
- **GPS source:** QMX+ Internal

Then restart the QMX+. The second port answers CAT commands too, so do not
choose it as a radio's port anywhere.

A card made for this radio, with its enclosure, is in
[Type B (USB): Zero2Go Omini, for the QMX+](#type-b-usb-zero2go-omini-for-the-qmx).

### Wiring a PA1010D

One way: the Adafruit Mini GPS PA1010D on I2C bus 3, through a 4-wire STEMMA
QT cable. Picture to solder by: [the PA1010D's STEMMA QT cable on the hat's
header](docs/screenshots/digirig-zero/hat-gps-wiring.jpg). Where the board
then goes is in [Type A: Digirig Zero and GPS](#type-a-digirig-zero-and-gps).

<p align="center">
  <a href="docs/screenshots/enclosure/gps-cable-soldered.jpg"><img src="docs/screenshots/enclosure/gps-cable-soldered.jpg" width="440" alt="A Digirig Zero hat seen from above with the four wires of a STEMMA QT cable soldered to its header: red to pin 17, black to pin 30, blue to pin 29 and yellow to pin 31. The cable's white plug lies free below the hat"></a>
  <br>
  <sub>The four wires on the hat's header: red to pin 17, black to pin 30, blue to pin 29, yellow to pin 31</sub>
</p>

- Use the [Grove to STEMMA QT cable](https://www.adafruit.com/product/4528)
  (Adafruit 4528, 100 mm). The usual cable with a STEMMA QT plug at both ends
  is stiffer and harder to fit into the tight space between the GPS board and
  the hat.
- Cut off the large Grove plug, with the wires at the length you need. Plug
  the small STEMMA QT plug into either of the board's two sockets, and solder
  the four wires to the hat's header:
  - red (3.3 V) to pin 17
  - black (GND) to pin 30
  - blue (SDA) to pin 29 (GPIO 5)
  - yellow (SCL) to pin 31 (GPIO 6)
- **3.3 V only, never 5 V** (pins 2 and 4). The board pulls SDA and SCL up
  to its supply.
- Not pins 3 and 5 (I2C bus 1): on the hat that bus holds the sound chip at
  0x10, the GPS's own address. Bus 3 is the card's GPS bus. (A hat with a
  blank EEPROM swapped for a GPS on bus 1 would keep the hat's driver
  loaded on it.)

PPS and I2C need boot settings that are in [docs/pi-setup.md](docs/pi-setup.md);
the installer sets them. A card updated to this version uses
them after its next reboot.

### Time

The card's time comes from chrony, which replaces systemd-timesyncd.

- **Time server off:** the card keeps its own time from the internet
  (`2.debian.pool.ntp.org`) and from GPS.
- **Time server on:** the card serves GPS time only. Until GPS has a fix, it
  tells its clients that its time is not set; it never serves its own
  free-running clock.
- **A PA1010D on I2C** gives the card its time as well as its position:
  the card reads the time from each sentence with a fix, so it can set its
  clock with no internet. Like gpsd, it times each second's sentences from
  when they start to arrive. That is expected to be close enough for PPS to
  take over; the module's own delay is still to be measured on the bench.
- **PPS** (GPIO 4), when wired, makes the time sharper. The card uses a
  pulse only once its clock is within half a second, from the time of any
  GPS (USB or I2C) or from the internet. A PA1010D on the STEMMA QT
  cable plus its PPS wire is expected to be enough for the time server with
  no internet, once that bench measurement has set its offset.

A computer uses the card by setting its NTP server to `<card name>.local`
(`link705.local` for a card with its default name). In Access Point mode the
card also hands out its address as the NTP server by DHCP (option 42). Some
Linux clients take it from there; Windows, macOS and iOS do not by default,
so on those set the card as the NTP server by its name or address. The option
applies from the next time the access point starts. An iPhone or iPad cannot
be pointed at an NTP server at all. Apps may ask the card's NTP server or
gpsd themselves (a later qFT8 version, for example). After a card update, the
new time settings apply after the next reboot.

### Position, Pat and the emulator

gpsd answers on TCP port 2947 and the time server on UDP port 123; the card
announces both with Avahi. In Pat's config, add:

```json
"gpsd": {"addr": "link705.local:2947", "enable_http": true}
```

with your card's name in place of `link705`. The IC-705 emulator reads its
position from gpsd, for RadioMail. Answering the IC-705's own position
command is a later step.

### Over Tailscale

gpsd and the time server follow the same rule as the pages: while Tailscale
is in force, only through Tailscale; otherwise on the Wi-Fi.

### With the qFT8 bridge

qFT8 3.39's `--bridge` has no option to leave one port out, so while GPS is
on, qFT8 may still list a GPS port. Opening it fails, because gpsd holds it.

### Factory reset

A factory reset turns GPS and the time server off and removes their
settings.

## Hardware builds and enclosures

A card is built in one of two ways, Type A or Type B, depending on the radio. Each has a case
to print, in [`3DPrints/`](3DPrints/README.md).

| Build | For | On the Raspberry Pi Zero 2 W | GPS |
|---|---|---|---|
| [Type A: Digirig Zero and GPS](#type-a-digirig-zero-and-gps) | Radios wired by serial, audio and PTT cables, such as the Lab599 TX-500MP | A Digirig Zero hat and a GPS board | The card's own |
| [Type B (USB): Zero2Go Omini](#type-b-usb-zero2go-omini-for-the-qmx) | Radios with audio and CAT on one USB cable, such as the QRP Labs QMX+ | A Zero2Go Omini power supply | The radio's, over the same USB cable |

Both run the same image.

### Type A: Digirig Zero and GPS

A case to print for a card with the [Digirig Zero hat](#digirig-zero-hat)
soldered to the Pi and an Adafruit Mini GPS PA1010D
[wired to it](#wiring-a-pa1010d): about 71 × 37.5 × 35 mm closed, small
enough to fix to the side of the radio with hook-and-loop tape. The two
files to print, their openings and how to put it together are in
[`3DPrints/DigirigZero+GPS/`](3DPrints/DigirigZero+GPS/README.md).

<table>
  <tr valign="top">
    <td align="center" width="50%"><a href="3DPrints/DigirigZero+GPS/link705-enclosure-with-gps.png"><img src="3DPrints/DigirigZero+GPS/link705-enclosure-with-gps.png" width="400" alt="A drawing of the two printed parts: the shell, with a round dome on its top, four screw holes in its corners, four round holes and one slot in its long side, and two openings in its end; and below it the cap, a flat plate with a rim, two crossed ribs and four screw holes"></a><br><sub>The two parts: the shell with its dome, and the cap</sub></td>
    <td align="center" width="50%"><a href="docs/screenshots/enclosure/gps-on-hat-top.jpg"><img src="docs/screenshots/enclosure/gps-on-hat-top.jpg" width="400" alt="The GPS board lying on top of the hat, antenna up, held down with Kapton tape, the cable plugged into one of its two sockets; four brass standoffs stand at the corners"></a><br><sub>What goes inside: the GPS board on the hat, antenna up</sub></td>
  </tr>
  <tr valign="top">
    <td align="center" colspan="2"><a href="docs/screenshots/enclosure/gps-on-hat-front.jpg"><img src="docs/screenshots/enclosure/gps-on-hat-front.jpg" width="520" alt="The stack from the jack side: the Pi with its mini HDMI and two micro USB sockets below, the hat with its four jacks above it, the taped GPS board on top with the cable plugged in, and a standoff at each end"></a><br><sub>The stack from the jack side: the Pi, the hat, and the GPS board on top</sub></td>
  </tr>
</table>

- **The shell** (`link705-enclosure-gps-top.stl`) has a dome over the GPS
  antenna and leaves open the hat's four jacks, its 13.8 V power socket, the
  Pi's USB port and the SD card. It covers the Pi's HDMI socket and the Pi's
  own power socket: the card is powered through the hat.
- **The cap** (`link705-enclosure-cap.stl`) closes it under the Pi.
- The GPS board lies on top of the hat, over its DIP switches, with Kapton
  tape over its back: set the switches first.

**Bill of materials:** the parts, with links, are in
[the build's own page](3DPrints/DigirigZero+GPS/README.md#bill-of-materials).

### Type B (USB): Zero2Go Omini, for the QMX+

The QMX+ has its own sound card, CAT and GPS, and gives the card all three
over one USB cable. The card then needs no hat and no GPS board, only power:
the [Zero2Go Omini](https://www.adafruit.com/product/4114), a power supply
the size of the Pi that sits on its header and takes 3.5 to 28 V DC, so it
runs from the radio's 12 V supply. The case is about 71 × 36.5 × 20.5 mm
closed. The three files to print, their openings and how to put it together
are in [`3DPrints/Zero2Go Omini (QMX+)/`](3DPrints/Zero2Go%20Omini%20%28QMX+%29/README.md).

<p align="center">
  <a href="3DPrints/Zero2Go%20Omini%20%28QMX+%29/Link705%20Enclosure%20-%20Zero2Go.png"><img src="3DPrints/Zero2Go%20Omini%20%28QMX+%29/Link705%20Enclosure%20-%20Zero2Go.png" width="640" alt="A drawing of the three printed parts: a small round button; the shell, with a flat top, a round hole above a slot in its end, and in its long side a domed cable opening, a slot and three raised covers; and below it the cap, a flat plate with a rim, two crossed ribs and screw holes"></a>
  <br>
  <sub>The three parts: the button, the shell and the cap</sub>
</p>

<table>
  <tr valign="top">
    <td align="center"><a href="docs/screenshots/enclosure/zero2go-on-pi.jpg"><img src="docs/screenshots/enclosure/zero2go-on-pi.jpg" width="290" alt="A Zero2Go Omini, Rev2, on a Raspberry Pi Zero 2 W, lifted out of the open shell and resting on its edge: the 40-pin header along the top, the Zero2Go's small button at its left end, a red and a black wire in its two-lever wire terminal, a white battery socket and a USB-C socket; a yellow layer shows between the two boards at their edges. Inside the shell are the four screw posts, and the slot and the round hole in its end"></a><br><sub>What goes inside: the Zero2Go Omini on the Pi, the two power wires in its terminal</sub></td>
    <td align="center"><a href="docs/screenshots/enclosure/zero2go-enclosure-cables.jpg"><img src="docs/screenshots/enclosure/zero2go-enclosure-cables.jpg" width="148" alt="The closed black enclosure from above, lying on a carpet. A thin power lead comes out of the domed cable opening in its long side and ends in a barrel socket. Below it, a black elbow adapter is plugged into the slot for the Pi's USB port, and a braided USB cable with a grey metal plug is plugged into the adapter"></a><br><sub>Closed: the power lead, and the USB cable on its elbow adapter</sub></td>
    <td align="center"><a href="docs/screenshots/enclosure/qmx-with-enclosure.jpg"><img src="docs/screenshots/enclosure/qmx-with-enclosure.jpg" width="290" alt="A QRP Labs QMX+ seen from behind, with Link705 in its flat black 3D-printed enclosure fixed to the radio's side; the end of the enclosure that faces the camera has the slot for the SD card and the button. A braided USB cable runs from the radio's back panel to the card. A power splitter cable has one plug in the radio's DC socket and the other joined to the card's power lead, and its socket for the power supply lies free in front. The photo's background is cut away"></a><br><sub>On a QMX+: one USB cable to the radio, and a splitter that powers both</sub></td>
  </tr>
  <tr valign="top">
    <td align="center" colspan="3"><a href="docs/screenshots/enclosure/qmx-in-hand.jpg"><img src="docs/screenshots/enclosure/qmx-in-hand.jpg" width="460" alt="A QRP Labs QMX+ held on the palm of a hand, its front panel towards the camera and its display lit green on 7.074.00. The black Link705 enclosure is fixed to the radio's left side, and a cable leaves it towards the back"></a><br><sub>A network (and iOS) enabled QMX+, ready for a field day</sub></td>
  </tr>
</table>

- **The shell** has openings for the power wires, the Pi's USB port (for the
  radio), the button and the SD card.
- **The button** reaches the Zero2Go's own: press it to switch the card on
  after connecting power. To switch off, use "Shut down" on the Main page.
- **The cap** is the same as in the other build.
- Set the QMX+ up to stream its GPS as in [The QMX+](#the-qmx).

**Bill of materials:** the parts, with links, are in
[the build's own page](3DPrints/Zero2Go%20Omini%20%28QMX+%29/README.md#bill-of-materials).

## Tested with

- Raspberry Pi Zero 2 W, Raspberry Pi OS Lite (64-bit, Debian 13 "trixie")
- Lab599 TX-500MP with the LiNK500MP MK3 interface (CAT, GPS and audio on one USB cable)
- QRP Labs QMX+ (receive and transmit), and through the TCI Server with JTDX
  2.2.159 on a Mac (FT8 on 40 m, 2026-12-17)
- qFT8 3.42 as the bridge on the card, with the qFT8 3.41 app on an iPhone
- qFT8 3.46 as the bridge on the card, with qFT8 on a Mac, on the Wi-Fi and
  through Tailscale 1.106.5 (version 1.1, 2026-12-13)
- The Digirig Zero hat (prototype Rev 0.1) with the TX-500MP on Radio B and
  qFT8 3.47 as the bridge (version 1.2, 2026-12-15)
- An early release Digirig Zero hat, v0.2, with qFT8 3.50
- qFT8 3.53 as the bridge on the card

Other radios that qFT8 supports over USB or a regular Digirig should work
the same way, since the card passes them through untouched. Reports of what works with your radio are
very welcome. Other 64-bit Raspberry Pi boards will probably work but have
not been tried.

## Status

**1.5-beta10.** [TCIBridge (beta)](#tcibridge-beta) now comes with the card's
software: the TCI tab chooses between the two TCI servers, with nothing to
install and no download. A card that had TCIBridge installed keeps its choice;
the downloaded copy is removed.
While TCI is on, with either server, `http://<card name>.local:58080` now opens
the card's [Radio tab](#the-radio-for-tci-and-varanny). TCIBridge's own page
is kept for the card's own use and answers the card itself only.
For the TX-500MP, TCIBridge now answers TCI's `rx_filter_band` in DIG and USB,
as the card's own server does: a program can read the radio's receive filter
and ask for one, and is told the filter the radio then uses. Tried on a
TX-500MP with a test program and with RadioMail. TCIBridge also puts the
TX-500MP in DIG when it starts: before, a program that found DIG already named
sent no mode, and the radio transmitted in the mode it had been left in, at a
fraction of its power in USB [to be confirmed on the bench].
[Hamlib Streaming (Experimental)](#hamlib-streaming-experimental) is built from
the updated streaming code (Hamlib pull requests 2484 and 2475), and `rigctld`
now announces itself on the network. Receive has been tried on a TX-500MP with
this build, transmitting has not.
The card's own TCI server now answers a program that ends a
transmission (TCI's `trx:0,false`) when the radio is back in receive: after the
transmit audio it still held has played out and the radio has been unkeyed, a
few tenths of a second later. Before, it answered at once, while the radio
still transmitted; RadioMail, which starts listening on that answer, then
logged "the radio is still keyed". The answer waits 0.7 s at most, because JTDX
gives it 1 s. With JTDX and RadioMail on a card and a radio this is yet to be
tried [to be confirmed on the bench]. TCIBridge (beta) answers at once, as
before.

**1.5-beta9.** A new build of [TCIBridge (beta)](#tcibridge-beta),
1.0.6-link705.2. A program that asks for its audio in one channel (the TCI
command `audio_stream_channels`) now gets it in one channel, and is asked for
its transmit audio in the block size it named. RadioMail asks for this: with
the build before, it connected to TCIBridge and then said that the radio is
not sending audio. A program that does not ask for one channel gets what it
got before. On a card that has TCIBridge installed the TCI tab offers
**Update** (the card needs the internet for it). RadioMail with TCIBridge on a
card and a radio is yet to be tried [to be confirmed on the bench]. The qFT8
version the card was tested with is 3.53.

**1.5-beta8.** A new mode to try, [Hamlib Streaming
(Experimental)](#hamlib-streaming-experimental): a switch on the Main page that
runs `rigctld` of a Hamlib 5.0 build with the radio's audio as Hamlib streams,
for programs built from the same Hamlib. The sound card audio source and the
guard in that build are this project's additions, not part of Hamlib. It serves the radio saved on the
Radio tab, is announced on the network by Bonjour and refuses CW. The card
builds it from a second Hamlib of its own; the one that TCI and Varanny use is
unchanged. Receive has been tried on a TX-500MP, transmitting has not; a
program has to be given the card's IPv4 address, not its name. A card on 1.3 or later updates
to it from its Update tab (with **Betas** switched on).

**1.5-beta7.** The TCI Server always tells a program the card's own name,
`link705` or `link705-<card name>`. A setting for trials that could give
another name (`TCI_DEVICE_AS`, for RadioMail builds that listed only an
OpenX6X00 radio) is removed; one left on a card does nothing. RadioMail 2.1.1
finds the card's TCI Server by itself and lists it under the card's name.

**1.5-beta6.** A new tab, **Radio**, holds the radio that the TCI Server and
Varanny serve: its model from Hamlib's list, the CAT port, the baud rate, the
PTT method and the sound card, with a line that says whether the radio
answers. See [The radio for TCI and Varanny](#the-radio-for-tci-and-varanny).
The TCI and Varanny tabs have lost their radio boxes, and
[TCIBridge](#tcibridge-beta) takes its settings from the same tab. Hamlib,
XARA and Varanny are built from source, for the image and by `install.sh`.
Link705 also comes as a program for a Linux computer, as a deb and as an
AppImage: see [On a Linux computer](#on-a-linux-computer-experimental).
These packages are experimental. The Link705 card on a Raspberry Pi Zero 2 W is the only fully tested way to run Link705 so far. That card is made from the ready image, or by a manual build on your own Raspberry Pi OS card with `install.sh`.
No package has been tried on a radio yet.

**1.5-beta3.** Two faults of the card's own TCI server are fixed. Both had
one cause: what the server read from the radio just before a program's
command was told to the program, just after it, as a change on the radio. A
program that keyed the radio could be told at once that the radio was
receiving, and RadioMail then sent no audio for that transmission (about one
in thirty). And a receive filter asked for together with a new mode could be
chosen from the filters of the mode just left (1.5-beta2 only).

**1.5-beta2.** The card's own TCI server answers TCI's `rx_filter_band`: a
program can read the radio's receive filter and ask for one, and is told the
filter the radio then uses. For the TX-500MP, with its four receive filters
as measured. The server's first line to a program is now `protocol:esdr,2.1`
(`Link705,2.1` before). Its log says how long after a program ended a
transmission the radio went back to receive.

**1.5-beta1.** A second TCI server to try: [TCIBridge](#tcibridge-beta) by
Chris Olson, AC9KH, installed and chosen on the TCI tab. A beta: the card's
own TCI server is unchanged and stays the default, and a card that does not
install TCIBridge runs as 1.4.1 does. Cards update to a beta only with
**Betas** switched on on the Update tab.

**1.4.1.** The TCI Server is announced on the network (Bonjour, service type
`_tci._tcp`) while TCI is switched on, so a program that looks for TCI servers
finds the card without its address being typed. The server now tells
programs the card's name, `link705` or `link705-<card name>`, where it told
them the radio's. A program on a Mac or an iPhone
that connects to the card by name no longer loses its connection: such a
program tries the card's IPv6 and IPv4 addresses side by side, and the TCI
Server answered the spare one with a refusal that ended both. The server's log
gives the level of each transmission's audio, for when a program's level is
too low or too high for the radio. A card on 1.3 or later updates to it from
its Update tab.

**1.4.** Adds [Varanny](#winlink-with-radiomail-varanny-and-xara): a switch on
the Main page that makes the card a Winlink modem for RadioMail, with XARA as
the modem. With a TX-500MP and RadioMail 2 on an iPhone it sent an email through
a Winlink gateway on the air; a message received and the QMX+ are still
[to be confirmed on the bench]. XARA is built with the card's patch for the
QMX+'s transmit level. While Varanny is in use, the card's log says which
frequency RadioMail set and where the radio then was. The qFT8 version the
card was tested with is 3.50. A card on 1.3 or later, or on a 1.4 beta,
updates to it from its Update tab; an older card flashes this image.

**1.3.2.** Fixes 1.3.1's check for a [Digirig Zero](#digirig-zero-hat)
whose EEPROM is blank, as production hats come: 1.3.1 missed the hat on a
freshly flashed card. Now it is found at boot, and the card restarts once
the first time. A card on 1.3 or 1.3.1 updates to it from its Update tab.

**1.3.** Adds the [TCI Server](#tci-server), with
its TCI tab and automatic detection of the radio,
[updates from the card's Update tab](#updating-a-card), switched on at the
bottom of the Main page, with a Betas switch on the Update tab, and
[GPS and a time server](#gps-and-the-time-server), switched on from the Main page.
A reload, Back or a restored tab no longer sends a form again. A card on
a 1.3 beta updates to it from its Update tab (a card
coming from 1.3-beta1 then shows Updates off until it is switched on again);
a card on 1.2 flashes this image. 1.2 added the [Digirig Zero hat](#digirig-zero-hat); its Radio A
(`/dev/ttySC0`) has not been tried with a radio yet. The qFT8 bridge
appliance is the part that is ready. The
repository also holds `link705d`, the start of an **Icom IC-705 network
emulator** that will let apps written for the IC-705 (such as RadioMail for
Winlink) use other radios. It is under construction and hidden on the card
until it works.

Not yet tried on a real card: `install.sh`'s build of Link705's programs,
Hamlib, XARA and Varanny on the Pi (tested only in an arm64 container, the
last three with a Pi Zero 2 W's memory). Nor have the builds of TCIBridge and
of the second Hamlib, of Hamlib Streaming. Reports are welcome.

## How the image is built

Every merge to `main` that brings a new version builds the image on GitHub
Actions and publishes it as a [release](https://github.com/AC8L/Link705/releases): the image, the update
file that cards on 1.3 or later install from their Update tab, and
`SHA256SUMS`. The [packages](docs/packages.md) come after them, and
`SHA256SUMS` covers all of these files. Every pull request builds the image too
and attaches it to the run. The workflow uses the same
[`image/build-image.sh`](image/build-image.sh) as way C.

A change that is documentation only (`README.md`, `LICENSE`, `docs/`,
`3DPrints/`) builds nothing, and a merge that leaves `VERSION` as it was
makes no release: no card would get anything new.

For development: `make test` runs the shell, web and Go tests, `make build`
cross-compiles the Go programs and builds both Hamlibs, XARA, Varanny and
TCIBridge in containers (it needs Docker), and `make card-install PI=<user>@<host>`
installs the working tree on a card over SSH. See
[`docs/development.md`](docs/development.md) and
[`docs/pi-setup.md`](docs/pi-setup.md).

## Repository layout

| Path | Contents |
|---|---|
| `web/` | The card's web pages: a small Flask app, plain files that are easy to change, with their tests |
| `deploy/` | systemd units, the helpers behind the pages, radio model files, settings examples, and the pins of the programs built from source (`hamlib.source`, `hamlib-stream.source`, `varanny.source`, `tcibridge.source`) |
| `tci/` | The TCI server and Varanny's rig control: plain Python (the standard library only), with their tests |
| `station/` | The program that serves the pages and runs the services on a computer without the card's system |
| `packaging/` | The deb and the AppImage: build scripts, pinned sources, tests |
| `third_party/xara/` | The source archives of XARA, the modem Varanny starts, with their sums |
| `install.sh` | The one-line installer for a running Raspberry Pi OS card |
| `scripts/` | The card installer, the qFT8 installer, the builds of both Hamlibs, XARA, Varanny and TCIBridge, and the shell tests |
| `image/` | The image builder (`docker-build.sh`, `build-image.sh`), the pinned stock image, and the card's first-boot step |
| `cmd/`, `internal/` | Go programs: `link705d` (IC-705 emulator, in progress), `benchprobe` (bench tool), `capdump` (Icom LAN capture decoder) |
| `docs/` | Setting up and using the card, and development notes |
| `3DPrints/` | The [3D-printed enclosures](#hardware-builds-and-enclosures), one folder for each build: the STL files and how to put it together |

## Contributing

Issues and pull requests are welcome. `main` is protected: every change
reaches it through a pull request, and its image build must pass (a change
to the documentation alone builds none). Day-to-day
development happens on the `dev-AC8L` branch, which is synced from the
maintainer's working tree. Accepted contributions are carried over there,
so that the next sync keeps them.

## License

Copyright © 2026 Sardar Azari. Licensed under the [MIT License](LICENSE).

### Third-Party Components

The card's image and update file bundle **XARA** (`MIT`, with one patch;
currently maintained by [NR5P](https://github.com/NR5P/xara)), **Varanny**
(`MIT`), built unmodified from
[islandmagic/varanny](https://github.com/islandmagic/varanny), and **Hamlib**
(`GPLv2+` programs, `LGPLv2.1+` library), built unmodified from
[AC8L/Hamlib](https://github.com/AC8L/Hamlib), which has the TX-500MP. For
Hamlib Streaming (Experimental) they bundle a second **Hamlib** `rigctld`,
under the same licences, built from the branch
[`link705-stream`](https://github.com/AC8L/Hamlib/tree/link705-stream) of
AC8L/Hamlib; this one is not unmodified: this project added a sound card
stream source, a guard in `rigctld` and its announcement on the network
(`--announce`). Avahi's client library (`LGPL-2.1-or-later`) is linked into it.
They also bundle **TCIBridge**
(`BSD 3-Clause`, by Chris Olson, AC9KH), built from the branch
[`link705`](https://github.com/AC8L/TCIBridge/tree/link705) of AC8L/TCIBridge.
The image also has the Linux **ES8328 driver** (`GPLv2`, with Digirig's patch) and
Raspberry Pi OS with Debian's packages. **qFT8**
(© Luis Quesada Torres, all rights reserved) and **Tailscale**
(`BSD 3-Clause`) are not included: the card downloads them when you ask for
them. See [`THIRD-PARTY-LICENSES.txt`](deploy/licenses/THIRD-PARTY-LICENSES.txt)
for license details and corresponding source code links.

The [packages](docs/packages.md) hold XARA, Varanny and Hamlib too, and the
AppImage also Python, Flask and Waitress with their parts, alsa-utils and the
AppImage runtime: see the packages' own
[`THIRD-PARTY-LICENSES.txt`](packaging/common/THIRD-PARTY-LICENSES.txt). The
source of the GPL and LGPL parts is in each release that has packages, as
`link705-<version>-package-sources.tar.gz`.

<p align="center"><br><b>73 de AC8L</b></p>
