# The card's address: a card whose bridge has not been given a name answers at
# link705.local; one that has, at <bridge name>.local (the name on its Main
# page): run make PI=pi@<bridge-name>.local ...
PI ?= pi@link705.local
# Extra benchprobe flags for make probe, e.g. PROBE_ARGS='-dtr=true -allow-tx'
# (a raised DTR/RTS line may key the radio while a port is open: dummy load first).
PROBE_ARGS ?=

# qFT8 runs on the Pi as a bridge for qFT8 on the phone. The program is not
# committed: it is downloaded to downloads/ and checked against deploy/qft8.sha256.
QFT8_VERSION ?= $(shell cat deploy/qft8.version)
QFT8_TARBALL = qFT8-v$(QFT8_VERSION)-linux-arm64.tar.gz
QFT8_URL = https://github.com/lquesada/qFT8/releases/download/v$(QFT8_VERSION)/$(QFT8_TARBALL)
# Where the archive is put on the Pi before installing: on the card's disk, not
# in /tmp or /var/tmp, which are held in memory on the read-only card. The
# archive is deleted once installed. Not qft8-fetch's staging directory, which
# that empties whenever it runs.
QFT8_STAGING = /var/lib/link705/staging-manual

# Where card-install puts the installer and its files on the Pi for the run.
CARD_INSTALL_DIR = /var/tmp/link705-install

# Starts a command line run on the Pi that writes to the card. It sets $r to
# card-run, which opens the card, runs a command and puts the card back as it
# found it, or to nothing on a card set up before card-run existed (which is
# writable). Use it as: ssh $(PI) '$(CARD_RUN) sudo $$r <command>'.
CARD_RUN = r=/usr/local/lib/link705/card-run; [ -x $$r ] || r=;

.PHONY: test test-sh test-docs venv test-web test-tci test-station test-linux build card-install deploy logs probe bridge-fetch bridge-install \
	use-bridge use-link705d use-tci use-varanny use-hamlib tci-logs varanny-logs hamlib-logs bridge-logs bridge-password bridge-cat image update-file sync-public

# The Go programs are built and tested with exactly the Go of go.mod's
# toolchain line, whatever Go is installed: go fetches that one once if it has
# to, checked by Go's checksum database.
PINNED_GO = v=$$(bash scripts/pinned-go.sh) && GOTOOLCHAIN=$$v

test: test-sh test-web test-tci test-station
	$(PINNED_GO) go test ./...

# The Python tests need Flask, Waitress and pytest, kept in a virtual
# environment. It is made, or completed, when one of them is missing.
venv:
	.venv/bin/python -c 'import flask, waitress, pytest' 2>/dev/null || { python3 -m venv .venv && .venv/bin/pip install -q -r web/requirements-dev.txt; }

test-web: venv
	.venv/bin/pytest -q web/tests

# The TCI server's tests: the standard library and pytest only.
test-tci: venv
	.venv/bin/pytest -q tci/tests

# The station's tests: the program the install packages run.
test-station: venv
	.venv/bin/pytest -q station/tests

# The tests that read documentation: the card's name in the guides, the
# pictures' metadata, and the design of the install packages. test-sh runs them
# too; the workflow runs them alone for a pull request that is documentation
# only. A new test that reads documentation goes here too.
test-docs:
	bash scripts/bridge-name_test.sh
	bash scripts/image-metadata_test.sh
	bash packaging/common/stage_test.sh

test-sh: test-sh-packages test-sh-network test-sh-card test-sh-services

# make test-sh in four parts. On GitHub the three parts of the card run side
# by side, each about six minutes, and the fourth only when the install
# packages are built (the workflow's job "Shell tests"). The parts are cut for
# their length, not for their subject: a new test goes into the shortest, and
# scripts/build-workflow_test.sh sees that each test is in exactly one part.
.PHONY: test-sh-packages test-sh-network test-sh-card test-sh-services

# The install packages' own tests. packaging/common and packaging/release are
# not among them: the card's builds and every release use those scripts.
test-sh-packages:
	for t in packaging/appimage/*_test.sh packaging/deb/*_test.sh; do bash $$t || exit 1; done

test-sh-network:
	for t in packaging/common/*_test.sh packaging/release/*_test.sh; do bash $$t || exit 1; done
	bash scripts/tailscale-bind_test.sh
	bash scripts/bridge-password_test.sh
	bash scripts/tailscale_test.sh
	bash scripts/tailscaled-unit_test.sh
	bash scripts/wifi_test.sh
	bash scripts/net-choose_test.sh
	bash scripts/bridge-name_test.sh
	bash scripts/ssh-login_test.sh
	bash scripts/pins_test.sh
	bash scripts/pinned-go_test.sh
	bash scripts/docker-build_test.sh
	bash scripts/build-image_test.sh
	bash scripts/build-workflow_test.sh
	bash scripts/packages-workflow_test.sh
	bash scripts/docs-only_test.sh
	bash scripts/image-metadata_test.sh
	bash scripts/licenses_test.sh

test-sh-card:
	bash scripts/hat-lib_test.sh
	bash scripts/sound-defaults-unit_test.sh
	bash scripts/card-lib_test.sh
	bash scripts/card-lock_linux_test.sh
	bash scripts/readonly-fstab_test.sh
	bash scripts/set-mode_test.sh
	bash scripts/gps-boot_test.sh
	bash scripts/hat-boot-unit_test.sh
	bash scripts/gps-devices_test.sh
	bash scripts/gps-switch_test.sh
	bash scripts/gps-run_test.sh
	bash scripts/gps-unit_test.sh
	bash scripts/gps-chrony_test.sh
	bash scripts/update_test.sh
	bash scripts/tailscale-watch_test.sh
	bash scripts/factory-reset_test.sh
	bash scripts/under-clean_test.sh
	bash scripts/radio-save_test.sh
	bash scripts/radio_test.sh
	bash scripts/find-ports_test.sh
	bash scripts/helpers-env_test.sh
	bash scripts/sound_test.sh

test-sh-services:
	bash scripts/stage-card_test.sh
	bash scripts/make-update-file_test.sh
	bash scripts/build-xara_test.sh
	bash scripts/build-hamlib_test.sh
	bash scripts/build-varanny_test.sh
	bash scripts/build-tcibridge_test.sh
	bash scripts/install_test.sh
	bash scripts/sync-public_test.sh
	bash scripts/install-qft8_test.sh
	bash scripts/qft8-bridge-run_test.sh
	bash scripts/bridge-env-update_test.sh
	bash scripts/bridge-precheck_test.sh
	bash scripts/qft8-bridge-unit_test.sh
	bash scripts/bridge-radio_test.sh
	bash scripts/bridge-levels_test.sh
	bash scripts/tci-run_test.sh
	bash scripts/tci-unit_test.sh
	bash scripts/tci-page_test.sh
	bash scripts/tci-announce_test.sh
	bash scripts/hamlib-announce_test.sh
	bash scripts/tcibridge-audio_test.sh
	bash scripts/tcibridge-ports_test.sh
	bash scripts/tcibridge-run_test.sh
	bash scripts/tcibridge-unit_test.sh
	bash scripts/tcibridge_test.sh
	bash scripts/varanny-save_test.sh
	bash scripts/varanny-run_test.sh
	bash scripts/varanny-launch_test.sh
	bash scripts/varanny-unit_test.sh
	bash scripts/hamlib-run_test.sh
	bash scripts/hamlib-unit_test.sh
	bash scripts/qft8-fetch_test.sh
	bash scripts/bridge-once_test.sh
	bash scripts/install-card_test.sh
	bash scripts/mdns-name_test.sh

# The shell tests on Linux, in the Debian image of the builds, where flock is
# real (this Mac has none, so card-lock_linux_test.sh skips here). The repository is
# mounted read-only and copied inside, so nothing is written back. The tests run
# as an ordinary user, since root passes checks that a user fails, and the other
# way round; --init reaps the processes a test leaves to its parent, or they
# stay as zombies and pass for running. Not part of make test: it needs Docker.
test-linux:
	image=$$(bash scripts/pinned-image.sh DEBIAN) && docker run --rm --init -v "$(CURDIR)":/src:ro "$$image" bash -c \
		'apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends make bash util-linux python3 procps git perl rsync xz-utils curl >/dev/null && useradd -m tester && cp -a /src /work && chown -R tester: /work && cd /work && runuser -u tester -- make test-sh'

build:
	$(PINNED_GO) CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -o bin/linux-arm64/ ./cmd/...
	bash scripts/build-xara.sh
	bash scripts/build-hamlib.sh
	bash scripts/build-varanny.sh
	bash scripts/build-tcibridge.sh
	bash scripts/build-hamlib.sh --stream

# Installs everything on the card, or brings it up to date: the programs, the
# helpers, the web pages, the units, the settings files if missing, and the
# read-only card from the next reboot (scripts/install-card.sh). Safe to run
# again.
card-install: build
	ssh $(PI) 'command -v rsync >/dev/null || { sudo apt-get update && sudo apt-get install -y rsync; }'
	d=$$(mktemp -d) && trap 'rm -rf "$$d"' EXIT && \
	scripts/stage-card.sh . "$$d/stage" bin/linux-arm64 && \
	ssh $(PI) mkdir -p $(CARD_INSTALL_DIR) && \
	rsync -a --delete "$$d/stage/" $(PI):$(CARD_INSTALL_DIR)/
	ssh -t $(PI) "sudo bash $(CARD_INSTALL_DIR)/scripts/install-card.sh"

# The copy and the restart run inside one opened card: a running link705d
# holds its old program open until it is restarted, and the card cannot be
# made read-only while it does.
deploy: build
	d=$$(ssh $(PI) mktemp -d) && \
	scp bin/linux-arm64/* $(PI):$$d/ && \
	ssh -t $(PI) '$(CARD_RUN) sudo $$r sh -c "install -m 0755 '"$$d"'/* /usr/local/bin/ && systemctl try-restart link705d"'

logs:
	ssh $(PI) journalctl -u link705d -f -n 50

probe:
	ssh $(PI) 'rm -rf /tmp/bench && benchprobe all -out /tmp/bench $(PROBE_ARGS)'
	stamp=$$(date +%Y%m%d-%H%M); \
	mkdir -p bench/$$stamp && \
	rsync -a $(PI):/tmp/bench/ bench/$$stamp/ && \
	echo "saved bench/$$stamp/"

bridge-fetch:
	mkdir -p downloads
	test -f downloads/$(QFT8_TARBALL) || curl -fL -o downloads/$(QFT8_TARBALL) $(QFT8_URL)
	cd downloads && grep ' $(QFT8_TARBALL)$$' ../deploy/qft8.sha256 | shasum -a 256 -c -

# The archive goes straight onto the card's disk through ssh; the checksum and
# the install script are small and go to /tmp.
bridge-install: bridge-fetch
	d=$$(ssh $(PI) mktemp -d) && \
	scp deploy/qft8.sha256 scripts/install-qft8.sh $(PI):$$d/ && \
	ssh $(PI) '$(CARD_RUN) sudo $$r sh -c "mkdir -p $(QFT8_STAGING) && cat > $(QFT8_STAGING)/$(QFT8_TARBALL)"' \
		< downloads/$(QFT8_TARBALL) && \
	ssh -t $(PI) '$(CARD_RUN) sudo $$r bash '"$$d"'/install-qft8.sh $(QFT8_STAGING)/$(QFT8_TARBALL) '"$$d"'/qft8.sha256; rc=$$?; sudo $$r rm -f $(QFT8_STAGING)/$(QFT8_TARBALL); exit $$rc'

# The bridge and link705d never hold the radio together. These two targets
# choose which one runs now and at boot, through set-mode, as the Main page
# does: the radio lock, the bridge's pre-start check (its message is shown
# here), and the card opened only for the unit links.
use-bridge:
	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode bridge

use-link705d:
	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode emulator

# The TCI server, with the radio chosen on the Initialize page.
use-tci:
	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode tci

tci-logs:
	ssh $(PI) journalctl -u link705-tci -f -n 50

# Varanny, with the radio found as for TCI.
use-varanny:
	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode varanny

varanny-logs:
	ssh $(PI) journalctl -u link705-varanny -f -n 50

# Hamlib Streaming (Experimental), with the radio found as for TCI.
use-hamlib:
	ssh -t $(PI) sudo /usr/local/lib/link705/set-mode hamlib

hamlib-logs:
	ssh $(PI) journalctl -u link705-hamlib -f -n 50

bridge-logs:
	ssh $(PI) journalctl -u qft8-bridge -f -n 50

# Prints the bridge's password in force, to be typed into qFT8 on the phone:
# a password of one's own if one is set on the Main page, otherwise the one
# the bridge made at its first start. Keep it out of the repository. (qFT8's
# own --show-password is not used: it prints the password and then tries to
# start a second bridge.)
bridge-password:
	ssh $(PI) sudo /usr/local/lib/link705/bridge-password show

# Shows every CAT command qFT8 sends to the radio and every reply, live.
# It only watches. Stop with Ctrl-C.
bridge-cat:
	ssh -t $(PI) sudo /usr/local/lib/link705/watch-cat

# Builds the SD card image into dist/ with image/docker-build.sh: in a
# privileged Debian container with Go, since the build needs Linux, root and
# loop devices. On an arm64 Mac it runs at full speed. The stock image is
# downloaded into .image-work/ once and reused. IMAGE_ARGS passes options to
# image/build-image.sh, e.g. IMAGE_ARGS='--wifi-country DE'.
IMAGE_ARGS ?=
image:
	bash image/docker-build.sh $(IMAGE_ARGS)

# Makes the update file in dist/ for the bench, without an image build:
#   make update-file BASE_OS=<file with raspios= and kernels= lines> [UPDATE_VERSION=x.y.z]
# The programs are built and staged as in the image build (UPDATE_VERSION is the
# version the file carries, default VERSION); the file is
# dist/link705-<version>-update.tar.gz, and is not checksummed or published.
UPDATE_VERSION ?=
update-file: build
	@test -n "$(BASE_OS)" || { echo "usage: make update-file BASE_OS=<file> [UPDATE_VERSION=x.y.z]" >&2; exit 2; }
	@set -e; d=$$(mktemp -d); trap 'rm -rf "$$d"' EXIT; \
	  v="$(UPDATE_VERSION)"; [ -n "$$v" ] || v=$$(tr -d '[:space:]' < VERSION); \
	  bash scripts/stage-card.sh . "$$d/stage" bin/linux-arm64 $(UPDATE_VERSION); \
	  bash scripts/make-update-file.sh --stage "$$d/stage" --base-os "$(BASE_OS)" \
	    --commit "$$(git rev-parse --short=12 HEAD)" --out dist --name "link705-$$v"

# Copies the public part of this repository to ../Link705 (branch dev-AC8L),
# committed and pushed; see scripts/sync-public.sh. Commit here first: only
# committed files are synced.
sync-public:
	bash scripts/sync-public.sh --push
