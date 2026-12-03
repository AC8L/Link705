#!/usr/bin/env bash
# bridge-name-default: prints the card's own name for the bridge, link705,
# and exits 0, always. Installed as /usr/local/lib/link705/bridge-name-default.
# The bridge goes by it when QFT8_BRIDGE_NAME in its settings file is empty or
# missing (a fresh card, and a card after a factory reset), and the card then
# answers at link705.local. Run by qft8-bridge-run (as the user qft8),
# bridge-once, bridge-name and mdns-name; takes no argument.
#
# It reads nothing: no serial number, no file, no LINK705_* setting. The name
# is the same on every card, so two cards on one network should each be given
# a name of their own on the Main page.
# card-state.py says the same name in Python (own_bridge_name); a test checks
# that the two agree.
echo link705
exit 0
