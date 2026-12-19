"""The part of WebSocket (RFC 6455) a TCI server needs, with the standard library.

The opening handshake, and frames: text and binary data, continuation,
close, ping and pong. Frames from a client are always masked; the server's
never are.
"""
import base64
import hashlib
import os
import struct

import pytest

from link705tci import wsproto


def client_request(key="dGhlIHNhbXBsZSBub25jZQ==", **headers):
    h = {"Host": "link705.local:40001", "Upgrade": "websocket", "Connection": "Upgrade",
         "Sec-WebSocket-Key": key, "Sec-WebSocket-Version": "13"}
    h.update(headers)
    lines = ["GET / HTTP/1.1"] + [f"{k}: {v}" for k, v in h.items() if v is not None]
    return ("\r\n".join(lines) + "\r\n\r\n").encode()


def masked(opcode, payload, fin=True, mask=b"\x01\x02\x03\x04"):
    head = bytes([(0x80 if fin else 0) | opcode])
    n = len(payload)
    if n < 126:
        head += bytes([0x80 | n])
    elif n < 65536:
        head += bytes([0x80 | 126]) + struct.pack(">H", n)
    else:
        head += bytes([0x80 | 127]) + struct.pack(">Q", n)
    return head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload))


# Handshake

def test_accept_key_is_the_rfc_example():
    assert wsproto.accept_key("dGhlIHNhbXBsZSBub25jZQ==") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="


def test_a_good_request_is_answered_101_with_the_accept_key():
    key = wsproto.read_key(client_request())
    resp = wsproto.handshake_response(key).decode()
    assert resp.startswith("HTTP/1.1 101 ")
    assert "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n" in resp
    assert resp.endswith("\r\n\r\n")


def test_header_names_are_matched_in_any_case():
    raw = client_request().replace(b"Sec-WebSocket-Key", b"sec-websocket-key")
    assert wsproto.read_key(raw) == "dGhlIHNhbXBsZSBub25jZQ=="


def test_connection_header_may_list_several_tokens():
    assert wsproto.read_key(client_request(Connection="keep-alive, Upgrade"))


@pytest.mark.parametrize("change", [dict(Upgrade=None), dict(Upgrade="h2c"),
                                    dict(**{"Sec-WebSocket-Key": None}),
                                    dict(**{"Sec-WebSocket-Version": "8"})])
def test_a_request_that_is_not_a_websocket_upgrade_is_refused(change):
    with pytest.raises(wsproto.HandshakeError):
        wsproto.read_key(client_request(**change))


def test_a_post_is_refused():
    raw = client_request().replace(b"GET /", b"POST /")
    with pytest.raises(wsproto.HandshakeError):
        wsproto.read_key(raw)


def test_refusal_is_a_plain_http_answer():
    resp = wsproto.refusal(503, "busy").decode()
    assert resp.startswith("HTTP/1.1 503 ") and resp.endswith("busy")


# Frames from the server

def test_server_text_frame_is_unmasked():
    assert wsproto.frame(wsproto.TEXT, b"ready;") == b"\x81\x06ready;"


@pytest.mark.parametrize("n,head", [(125, b"\x82\x7d"), (126, b"\x82\x7e\x00\x7e"),
                                    (70000, b"\x82\x7f" + struct.pack(">Q", 70000))])
def test_server_frame_lengths(n, head):
    assert wsproto.frame(wsproto.BINARY, b"x" * n).startswith(head)


# Frames from the client

def test_reader_unmasks_a_text_frame():
    r = wsproto.Reader()
    assert r.feed(masked(wsproto.TEXT, b"vfo:0,0;")) == [(wsproto.TEXT, b"vfo:0,0;")]


def test_reader_waits_for_a_frame_split_over_reads():
    data = masked(wsproto.BINARY, os.urandom(300))
    r = wsproto.Reader()
    got = []
    for i in range(0, len(data), 7):
        got += r.feed(data[i:i + 7])
    assert got == [(wsproto.BINARY, bytes(b ^ b"\x01\x02\x03\x04"[i % 4]
                                          for i, b in enumerate(data[8:])))]


def test_reader_reads_several_frames_in_one_read():
    r = wsproto.Reader()
    got = r.feed(masked(wsproto.TEXT, b"a;") + masked(wsproto.PING, b"p"))
    assert got == [(wsproto.TEXT, b"a;"), (wsproto.PING, b"p")]


def test_reader_joins_a_fragmented_message():
    r = wsproto.Reader()
    got = r.feed(masked(wsproto.TEXT, b"vfo:0,", fin=False) +
                 masked(wsproto.PING, b"") +              # control frames may come between
                 masked(wsproto.CONTINUATION, b"0;"))
    assert got == [(wsproto.PING, b""), (wsproto.TEXT, b"vfo:0,0;")]


def test_reader_reads_64_bit_lengths():
    payload = b"z" * 70000
    assert wsproto.Reader().feed(masked(wsproto.BINARY, payload)) == [(wsproto.BINARY, payload)]


def test_an_unmasked_client_frame_is_an_error():
    with pytest.raises(wsproto.ProtocolError):
        wsproto.Reader().feed(b"\x81\x02a;")


def test_a_message_over_the_limit_is_an_error():
    r = wsproto.Reader(limit=1000)
    with pytest.raises(wsproto.ProtocolError):
        r.feed(masked(wsproto.BINARY, b"x" * 1001))


def test_a_fragmented_message_over_the_limit_is_an_error():
    r = wsproto.Reader(limit=1000)
    with pytest.raises(wsproto.ProtocolError):
        r.feed(masked(wsproto.BINARY, b"x" * 600, fin=False) +
               masked(wsproto.CONTINUATION, b"x" * 600))


def test_a_continuation_with_nothing_to_continue_is_an_error():
    with pytest.raises(wsproto.ProtocolError):
        wsproto.Reader().feed(masked(wsproto.CONTINUATION, b"x"))


def test_close_frame_carries_its_code():
    got = wsproto.Reader().feed(masked(wsproto.CLOSE, struct.pack(">H", 1000) + b"bye"))
    assert got == [(wsproto.CLOSE, struct.pack(">H", 1000) + b"bye")]
