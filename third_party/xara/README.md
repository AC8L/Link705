# XARA source for the card

The card's Varanny starts XARA as its modem. XARA is built from the two
archives here, with the patches here applied, so a build needs no network for
the source.

- `xara-1.3.0.tar.gz`: the XaraNext 1.3.0 source as published (MIT; its
  `LICENSE` is `deploy/licenses/xara-LICENSE`), unpacking into one directory
  `xara/`.
- `xara-1.3.0-vendor.tar.xz`: the `cargo vendor --locked` output for it (adds
  `xara/vendor` and `xara/.cargo/config.toml`). Unpacked over the source from
  the same parent directory.
- `patches/xara-1.3.0-*.patch`: the card's own changes to that source,
  applied in name order (`patch -p1`, run where `xara/` was unpacked).
- `SHA256SUMS`: the sums of the archives and of every patch;
  `scripts/build-xara.sh` checks them first, and refuses a patch that is not
  listed.

XARA is currently maintained by NR5P: <https://github.com/NR5P/xara>. The
archives here are XaraNext 1.3.0, not that repository's code; look there first
for a newer version.

## Our patches

| Patch | What it does |
|---|---|
| `xara-1.3.0-drive-max.patch` | Adds `--drive-max-db M` (0 to 12, default 0): `--drive-db` may go up to M, for a radio that needs a louder signal (the QMX+). Above 0 the loudest peaks are clipped at full scale. Without the option XARA is unchanged. |

XARA keeps its signal 6 to 12 dB under full scale at a drive of 0 dB and takes
no drive above 0. The QMX+ wants a full-scale signal for full power and its
USB sound card has no level control. `varanny-modem` gives `--drive-max-db`
only for a drive above 0, and only as far as the radio's profile allows
(`XARA_DRIVE_MAX_DB` in `deploy/radios/*.model`; the QMX+'s has 12 and a drive
of 4, the TX-500MP's has none). The patch touches the command line
(`crates/xara/src/main.rs`), the station's options
(`crates/xara/src/station/mod.rs`), the limit of the web page's drive control
(`crates/xara/src/tnc.rs`; the card runs that page to look at only, without its
controls) and the
`README.md` that `xara --help` shows. The signal processing is untouched, and
the VARA commands `DRIVELEVEL` and `TUNE` are still held to 0 dB.

## Replacing them

Put the new archives here (same layout), write the new `SHA256SUMS`
(`shasum -a 256 xara-*.tar.* patches/*.patch > SHA256SUMS`), and change the
two archive names and the patches' name pattern in `scripts/build-xara.sh`
and `scripts/build-xara_test.sh` if the version changed. A patch is written
against one version: for a new one, first look whether XARA has its own way
above 0 dB (search for `drive_db` and "must be <= 0"); if it has, drop the
patch and give that to XARA in `deploy/helpers/varanny-modem.sh`; else make
the patch again (`diff -ruN -x vendor -x target -x .cargo -x Cargo.lock
a/xara b/xara`, leaving out `crates/xara/README.md`, a link to the top
`README.md`) and run XARA's own tests with it (`cargo test --release --locked
--offline`). The build starts again by itself: its stamp (`<OUT>.xara.stamp`, beside the output directory) holds the sum of
`SHA256SUMS`.

## The build

`make build` runs `scripts/build-xara.sh`, which does this in a `debian:trixie`
arm64 container (Docker) and leaves `bin/linux-arm64/xara`. The image build
(`image/docker-build.sh`) runs the same `scripts/build-xara.sh` on the host
first, in that container, and copies the program it built into the image's
build:

    apt-get install build-essential patch pkg-config rustc cargo libasound2-dev xz-utils
    tar -xzf xara-1.3.0.tar.gz && tar -xJf xara-1.3.0-vendor.tar.xz
    patch -p1 -i patches/xara-1.3.0-drive-max.patch
    cd xara && cargo build --release --locked --offline -p xara \
        --no-default-features --features alsa,registered
    strip target/release/xara

The program links only libasound, libm, libc and libgcc_s. It needs Rust 1.85
or later, which Debian 13 has.
