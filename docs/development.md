# Development notes

The card in detail, for people working on it: what each part does, the repository layout and the `make` targets. The project's front page is the [README](../README.md).


A Raspberry Pi Zero 2 W that puts the Lab599 TX-500MP on Wi-Fi for apps on a phone, tablet or computer. The Pi does two jobs, one at a time:

- **qFT8's own bridge**, for qFT8 on the client. This is qFT8's Linux build run with `--bridge`; nothing of it is in this repository. It needs no radio settings: it passes every radio plugged into the card through to the client, and qFT8 on the client chooses the radio's type, port and sound device. With a TX-500MP: select DIG on the radio by hand, and **never select a CW mode in qFT8**, in which the radio transmits continuously (`docs/pi-setup.md`, "Client settings").
- **`link705d`, an IC-705 network emulator**, for RadioMail 2. So far a skeleton, with the harness, bench bring-up and captures around it.

Only one of the two holds the radio: `make use-bridge` and `make use-link705d` switch.

The card's Main page says whether the bridge is on ("Bridge is On", "Bridge is Off", "Bridge has failed", also in the line under every page's title) and what to enter in qFT8 on the client: the address (the bridge's name with `.local`, which the card answers at, and its IP address), the password and the bridge's name (on a fresh card its own, `link705`, the same on every card; it can be changed there). On a fresh card the bridge's settings file (`/etc/link705/qft8-bridge.env`) has its radio keys empty, and the card sends nothing to any radio; before every start it raises the receive level of a USB sound device that is at zero. Filling in the radio keys makes the card look after one radio: it sends that radio's return-to-receive command (`RX;`) before every start of the bridge and after every stop, once every process of the bridge has gone (the launcher gives qFT8 10 seconds, then kills it; a port still busy is tried again for up to 5 seconds), once more when the bridge is switched off for good (Off, the emulator, a factory reset, Remove qFT8), and sets its sound levels. `docs/pi-setup.md` ("The radio the card looks after") gives the keys for a TX-500MP and how to set them by hand. The Initialize page, which chooses that one radio, is hidden with the IC-705 emulator until the emulator is built.

The qFT8 page installs, updates and removes qFT8, with a progress bar while it works. **Remove qFT8** keeps the bridge password and the settings, so installing it again needs nothing new on the clients. **Factory reset** on the Main page (in red, beside Reboot and Shut down; type RESET to confirm) puts the card back as a fresh install leaves it, with your login kept, without reflashing the SD card: qFT8, the bridge password, every saved Wi-Fi network, the sound levels, all settings, and what the first boot left on the SD card under the in-memory `/var/log` and `/var/lib/NetworkManager` (the logs from before the card became read-only: cloud-init's, which hold the Wi-Fi password set in Imager, the journal, the login records and the rest; NetworkManager's state) go, and the card restarts as its own network "Link-705" with the password "abcdefgh". The card's software and its users stay; on a card flashed from the image SSH is off again until a new password is generated on the Main page, and a card set up with the installer keeps its owner's SSH access. `docs/pi-setup.md` describes every page. Every page ends with a strip showing the card's version, the owner's callsign and the year (`ver 1.0 AC8L ©2026`); the version is the repository's `VERSION` file.

## Layout

- `cmd/link705d/` - daemon skeleton
- `cmd/benchprobe/` - bench tool for the Pi: finds the CAT and GPS serial ports, surveys CAT replies, logs GPS, checks audio, guarded PTT test
- `cmd/capdump/` - decodes Icom LAN packets from a pcap/pcapng capture
- `internal/cat/` - Kenwood TS-2000 CAT client (`cattest/`: fake radio for tests)
- `internal/nmea/` - NMEA sentence checks and GGA parsing
- `internal/icomlan/` - Icom LAN packet headers and CI-V frames
- `internal/capread/` - reads UDP datagrams from capture files
- `internal/probe/` - the logic behind benchprobe
- `internal/config/` - JSON config loading
- `deploy/` - systemd units for `link705d`, the qFT8 bridge, the web pages, the boot-time network choice, and the qFT8 download and removal (started from the qFT8 page, never at boot), and example settings for `link705d` and the bridge; the bridge's launcher (`qft8-bridge-run.sh`), the card's own name for the bridge, `link705`, used while none is set (`bridge-name-default.sh`, installed as `bridge-name-default`), pre-start check, return to receive and levels for a radio the card looks after (`qft8-bridge-radio.sh`), and the card's default sound levels for a USB sound device the owner has not saved (`qft8-bridge-levels.sh`, installed as `bridge-levels`; run before every start of the bridge and, through the udev rule `link705-sound-defaults.rules` and `link705-sound-defaults.service`, when such a device appears); the sudo rule for the pages; `remount`; the read-only card's lists; and the version of qFT8 the card was tested with and its checksum (`qft8.version`, `qft8.sha256`)
- `deploy/helpers/` - the small programs behind the pages, for modes, power, the bridge's password and name, the radio settings and ports, Wi-Fi, the sound levels, the network choice at boot, installing, updating, going back to an earlier and removing qFT8, the factory reset, the SSH login of a card flashed from the image, the card's state, and opening and closing the read-only card. The pages run ten of them as root through sudo (`card-state`, `set-mode`, `power`, `bridge-password`, `bridge-name`, `wifi`, `qft8-fetch`, `sound`, `factory-reset`, `ssh-login`); `radio-save` and `find-ports` belong to the Initialize page and come back into the sudo rule with it, once the IC-705 emulator is built; the others are run by a unit (`net-choose`), by other helpers (`bridge-once`, the shared `card-lib.sh`), by the `make` targets (`card-run`), by the installer (`readonly-fstab`), or by the installer and the factory reset (`under-clean`, which removes what the first boot left on the SD card under the in-memory mounts, the logs from before the card became read-only and NetworkManager's state; root only, not in the sudo rule)
- `card-state`'s report, besides the modes, qFT8, the radio and the network: `bridge.name`, `bridge.name_own` and `bridge.name_set` (the bridge's name in effect, the card's own, whether one is set), `network.mdns` (the name avahi answers to, or null), `ssh` (the Main page's "SSH login" box on a card flashed from the image: `offered`, true when the image named the login it manages in `/etc/link705/ssh-login`, which the first boot writes; `user`; `on`, whether `ssh.service` is active; `generated`, whether that login has a password of its own, after which `ssh-login generate` is refused until a factory reset), and `default_login` with `default_login_user` (true and the user's name while a card flashed from an image up to 1.0-Beta2 still has that image's public SSH password: the first boot of those images recorded the user and the password's hash in `/etc/link705/default-login`, root only, and `card-state` compares that hash with the user's in `/etc/shadow`; the hash itself is never reported; images from 1.0 on ship with SSH off and no password, and write no such file)
- `deploy/radios/` - one file per radio model (`tx500mp.model`): baud rates, the return-to-receive and ID commands, the sound card and its controls, qFT8's radio type
- `web/` - the card's web pages (Main, Wi-Fi, Sound, qFT8, and Initialize once the emulator is built), a Flask program in `web/link705web/`, with their tests in `web/tests/`
- `scripts/` - the card installer (`install-card.sh`), the qFT8 installer, the bridge's settings updater, the CAT watcher, capture and debugging scripts, and the shell tests
- `docs/` - Pi setup and these notes (in the maintainer's working tree also design specs, plans, bench results and a capture checklist, which are not published)
- `image/` - the SD card image builder (`build-image.sh`, `docker-build.sh`), the stock image it starts from (`base-image.conf`) and the card's first-boot step
- `install.sh` - installs or updates Link705 on a running Raspberry Pi OS Lite (64-bit) card
- `downloads/` - the qFT8 archive, fetched by `make bridge-fetch`; not committed

## Targets

- `make test` - run all tests: the shell tests, the pages' tests and the Go tests
- `make test-web` - only the pages' tests (makes `.venv/` with Flask and pytest the first time)
- `make test-linux` - the shell tests in a Debian container, where `flock` is real (this Mac has none); needs Docker and is not part of `make test`. It does not pass as a whole yet: older tests assume a Mac or a non-root user. The lock test in it passes.
- `make build` - cross-build for linux/arm64 into `bin/linux-arm64/`
- `make image` - build the SD card image into `dist/` in Docker (`image/docker-build.sh`)
- `make sync-public` - copy the public part of the maintainer's working tree to the public repository (`scripts/sync-public.sh`)
- `make card-install` - set up the card from a stock Raspberry Pi OS Lite system, or bring it up to date; safe to run again, also on a read-only card (`PI ?= pi@link705.local`; a card with this version answers at `<bridge name>.local`, so `make PI=pi@<bridge-name>.local card-install`)
- `make deploy` - build, install `link705d` and `benchprobe` on the Pi and restart `link705d` if it is running
- `make logs` - follow the daemon's journal on the Pi
- `make probe` - run `benchprobe all` on the Pi and copy the results to `bench/<YYYYMMDD-HHMM>/` (extra flags: `PROBE_ARGS=...`)

qFT8 bridge:

- `make bridge-fetch` - download the pinned qFT8 build to `downloads/` and check it against `deploy/qft8.sha256`
- `make bridge-install` - copy it to the Pi and install it under `/opt/qft8/` (the card itself installs qFT8 only from the qFT8 page, never by itself)
- `make use-bridge` - stop `link705d`, then start (or restart) the bridge and make it the one that starts at boot, as the Main page's switch does
- `make use-link705d` - the reverse
- `make bridge-logs` - follow the bridge's journal on the Pi
- `make bridge-password` - print the bridge's password in force, to type into qFT8 on the client: a password of one's own if one is set on the Main page, otherwise the one qFT8 made itself
- `make bridge-cat` - show live every CAT command qFT8 sends to the radio, and the replies

See `docs/pi-setup.md` for the Pi, the card's pages, the read-only card, the bench session and the qFT8 bridge.

## A test image before a public release

The image workflow (`.github/workflows/build-image.yml`) also runs in a private repository, for pull requests and for runs started by hand, never for a push. It builds a test image labelled with its commit, so that a card can be flashed and tried before the change goes to `AC8L/Link705`:

1. Open a pull request to `main` of the private repository, or start the workflow by hand on a branch (Actions, Build image, Run workflow).
2. When the run has finished, take the image from the run's page, under Artifacts (`link705-image-<commit>`), or with `gh run download <run id>`. It comes as a zip holding the `.img.xz` and `SHA256SUMS`; the run's summary gives the file name and its SHA-256. The artifact is kept 2 days.
3. The file is named `link705-<VERSION>-<commit>.img.xz`, and the strip at the foot of the card's pages shows `ver <VERSION>+<commit>` (for example `ver 1.0+08d1f12`). The page shows only letters, digits and `. _ + -`, so the commit follows a plus sign.
4. Flash the `.img.xz` with Raspberry Pi Imager (Choose OS, Use custom) and try the card.
5. When it is as wanted, merge, then sync to the public repository (`make sync-public`). In `AC8L/Link705` a pull request to `main` builds an image and its merge makes the release; that image carries no label.

`image/build-image.sh --build-label LABEL` is the option behind this: 1 to 16 of `A-Z a-z 0-9 . _ -`. A release build does not use it.
