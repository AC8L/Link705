#!/usr/bin/env bash
# gps-boot config <config.txt>   print config.txt with the GPS block at its end
#
# The block turns on PPS (GPIO 4) and I2C bus 3 (GPIO 5/6). The Pi's serial
# port is no GPS source (Sardar, 2026-12-18), so the UART stays as the image
# has it (off) and cmdline.txt is not the GPS's to change; a card an earlier
# version changed keeps its cmdline.txt.
#
# Pure text, like readonly-fstab: nothing is written. The installer writes the
# result (kept once as .link705-orig, cmp before mv). An earlier GPS block is
# replaced, so a second run gives the same text. Exit 1 with no output for a
# file that cannot be read; exit 2 for a wrong command line.
export LC_ALL=C
verb=${1:-}; file=${2:-}
[ $# -eq 2 ] && [ "$verb" = config ] || { echo "usage: gps-boot config <config.txt>" >&2; exit 2; }
[ -r "$file" ] && [ -f "$file" ] || { echo "gps-boot: cannot read '$file'" >&2; exit 1; }

case "$verb" in
  config)
    # Without the old block (its marker, this one or an earlier version's, and
    # the lines it holds: the PPS line with or without its pull, and the
    # earlier enable_uart=1) and without trailing blank lines; then a blank
    # line and the block. PPS is pulled down, so an unwired GPIO 4 gives
    # chrony no pulses.
    marker='# link705: GPS (PPS on GPIO 4, I2C bus 3 on GPIO 5/6)'
    oldmarker='# link705: GPS (serial port, PPS on GPIO 4, I2C bus 3 on GPIO 5/6)'
    body=$(awk -v marker="$marker" -v oldmarker="$oldmarker" '
      $0 == marker || $0 == oldmarker { inblock = 1; next }
      inblock && ($0 == "[all]" || $0 == "enable_uart=1" || $0 ~ /^dtoverlay=pps-gpio,gpiopin=[0-9]+(,pull=(down|up|off))?$/ || $0 == "dtparam=i2c_arm=on" || $0 ~ /^dtoverlay=i2c-gpio,bus=3,/) { next }
      { inblock = 0 }
      { print }
    ' "$file") || exit 1
    [ -z "$body" ] || printf '%s\n\n' "$body"
    printf '%s\n' "$marker" '[all]' 'dtoverlay=pps-gpio,gpiopin=4,pull=down' 'dtparam=i2c_arm=on' \
      'dtoverlay=i2c-gpio,bus=3,i2c_gpio_sda=5,i2c_gpio_scl=6'
    ;;
  *) echo "gps-boot: unknown command '$verb'" >&2; exit 2 ;;
esac
