"""LINK705_NETWORKS: a file of networks in place of the kernel's tables."""
import io

import pytest

from link705tci import server


def networks_file(tmp_path, monkeypatch, data):
    path = tmp_path / "networks"
    path.write_bytes(data)
    monkeypatch.setenv("LINK705_NETWORKS", str(path))
    return path


def admitted(ip):
    return server.is_local_address(ip, server.read_card_networks())


# ipaddress counts the documentation prefix 2001:db8::/32 as private, so the
# client that must be refused without the file has a global address.
def test_the_file_takes_the_place_of_proc_net(tmp_path, monkeypatch):
    networks_file(tmp_path, monkeypatch, b"2001:db8:1::/64\n2600:1700:1::/64\n")
    assert [str(n) for n in server.read_card_networks()] == \
        ["2001:db8:1::/64", "2600:1700:1::/64"]
    assert admitted("2001:db8:1::5")
    assert admitted("2600:1700:1::5")
    assert not admitted("2600:1700:2::5")


def test_the_file_is_read_again_for_every_client(tmp_path, monkeypatch):
    path = networks_file(tmp_path, monkeypatch, b"2600:1700:1::/64\n")
    allow = server.Server(None, None, capture=None, playback=None).allow
    assert allow("2600:1700:1::5")
    path.write_text("2600:1700:2::/64\n")
    assert not allow("2600:1700:1::5")
    assert allow("2600:1700:2::5")


def test_a_bad_line_and_a_default_route_admit_nobody(tmp_path, monkeypatch):
    networks_file(tmp_path, monkeypatch,
                  b"x\n\n0.0.0.0/0\n::/0\n8.8.8.8\n8.8.8.0/33\n1.2.3.4/0.0.0.0\n"
                  b"\xff\xfe\n2001:db8:1::/64\n")
    assert [str(n) for n in server.read_card_networks()] == ["2001:db8:1::/64"]
    assert not admitted("8.8.8.8")
    assert not admitted("2001:4860:4860::8888")


@pytest.mark.parametrize("path", ["gone", "", "."])
def test_a_file_that_is_not_there_gives_no_network(tmp_path, monkeypatch, path):
    monkeypatch.setenv("LINK705_NETWORKS", str(tmp_path / path) if path else "")
    assert server.read_card_networks() == []


def test_unset_reads_proc_net(monkeypatch):
    monkeypatch.delenv("LINK705_NETWORKS", raising=False)
    opened = []

    def fake(path, *args, **kwargs):
        opened.append(path)
        return io.StringIO("")
    monkeypatch.setattr(server, "open", fake, raising=False)
    assert server.read_card_networks() == []
    assert opened == ["/proc/net/route", "/proc/net/if_inet6"]
