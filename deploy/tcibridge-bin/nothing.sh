#!/bin/sh
# TCIBridge's amixer and avahi-publish-service on the card (one file,
# installed under both names in tcibridge-bin, first in TCIBridge's PATH).
#
# amixer: TCIBridge sets the sound card's PCM and Speaker to 100 % each time
# its audio starts. This does nothing instead, so the levels of the card's
# Sound page stay.
# avahi-publish-service: TCIBridge announces _tci._tcp itself when it finds
# this program. The card announces its TCI server already (tci-announce, with
# the card's own name), so this announces nothing.
exit 0
