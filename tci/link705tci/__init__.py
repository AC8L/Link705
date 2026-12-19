"""The card's TCI server: TCI clients on the network use the radio plugged into the card.

Design: docs/2026-12-17-tci-server-design.md. The protocol modules (frames,
protocol, safety) do no I/O, so they are tested without a radio, a sound card
or a network.
"""
