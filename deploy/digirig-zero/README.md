# Digirig Zero hat

Files for the [Digirig Zero](https://digirig.net), a Raspberry Pi hat with a
stereo codec (left = radio A, right = radio B) and a dual UART
(`/dev/ttySC0` radio A, `/dev/ttySC1` radio B). Taken from Digirig's
pre-release software bundle, version `8d0e848 2026-11-09`, with Digirig's
permission, unchanged:

| File | What |
|---|---|
| `digirig-zero-overlay.dts` | The hat's device-tree overlay. Compiled into `/boot/firmware/overlays/digirig-zero.dtbo` when the image is built; a hat with a programmed EEPROM names it, and the firmware loads it. |
| `es8388-shared-lrck.patch` | Digirig's patch to the kernel's ES8328 driver: the ES8388 of the hat has one LRCK pin. |
| `Makefile` | Builds the two modules out of the kernel tree. |

`sources.conf` (Link705's) pins the driver's sources: three files of
`raspberrypi/linux` at one commit, checked by SHA-256.
`image/digirig-zero-driver.sh` builds the driver for every kernel of the
image. The mixer defaults are Link705's own (`deploy/helpers/hat-lib.sh`):
Digirig's `digirig-zero-mixer.service` writes to the SD card, which is
read-only on a Link705 card.
