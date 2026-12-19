"""The Main page's GPS and Time server rows, the GPS tab and their routes."""
import html
import re

from conftest import CAT, GPS
from link705web.app import timeserver_row
from link705web.card import Result
from link705web.grid import maidenhead

PA = {"kind": "i2c", "path": "/dev/ttyGPS0", "label": "PA1010D (I2C, GPIO 5/6)", "mode": 3,
      "sats": 9, "state": "fix"}
# A source's path is the device `gps devices` gives gpsd: resolved, not by-id.
UB = {"kind": "ublox", "path": "/dev/ttyACM0", "label": "u-blox 7 (USB)",
      "mode": 0, "sats": 0, "state": "no-signal"}
QM = {"kind": "qmx", "path": "/dev/ttyACM1", "label": "QMX+ (USB, second port)",
      "mode": 0, "sats": 0, "state": "no-data"}


def text_of(r):
    """The page's words: tags dropped, entities read, white space made single."""
    return re.sub(r"\s+", " ", html.unescape(re.sub(r"<[^>]*>", "", r.get_data(as_text=True))))


def gps_on(card, sources=(), best=None, answered=True, **kw):
    g = card.state_value["gps"]
    g.update(switch=True, answered=answered, sources=list(sources), best=best, **kw)


def fix(card):
    gps_on(card, [PA], PA, lat=41.5, lon=-81.7)


def test_maidenhead_known_points():
    assert maidenhead(41.5, -81.7) == "EN91dm"
    assert maidenhead(0, 0) == "JJ00aa"
    assert maidenhead(-90, -180) == "AA00aa"
    assert maidenhead(90, 180) == "RR99xx"
    assert maidenhead(None, 1) == "" and maidenhead(91, 0) == "" and maidenhead(float("nan"), 0) == ""
    assert maidenhead("x", 0) == ""


def test_main_rows_off(client):
    t = text_of(client.get("/"))
    assert "GPS is Off" in t and "Time server is Off" in t
    assert 'href="/gps"' not in t


def test_main_row_fix_line(card, client):
    fix(card)
    t = text_of(client.get("/"))
    assert "GPS is On · 3D fix · EN91dm · 9 satellites · from PA1010D (I2C, GPIO 5/6)" in t
    assert "tx-500mp.local:2947" in t


def test_main_row_no_fix_lists_sources(card, client):
    gps_on(card, [UB, QM])
    t = text_of(client.get("/"))
    assert "GPS is On · no fix yet · u-blox 7 (USB): no signal · QMX+ (USB, second port): no data" in t
    assert 'status waiting' in client.get("/").get_data(as_text=True)


def test_main_row_no_gps_found(card, client):
    gps_on(card)
    assert "GPS is On · no GPS found · see the GPS tab" in text_of(client.get("/"))


def test_timeserver_waiting_line(card, client):
    gps_on(card)
    card.state_value["timeserver"] = {"switch": True, "tracking": {"synced": False}}
    t = text_of(client.get("/"))
    assert "Time server is On · waiting for GPS time; clients are told it is not set yet" in t


def test_timeserver_synced_line(card, client):
    gps_on(card)
    card.state_value["timeserver"] = {"switch": True, "tracking": {
        "synced": True, "refid": "PPS", "stratum": 1, "offset": 0.0}}
    assert "Time server is On · from GPS (PPS)" in text_of(client.get("/"))


def test_gps_off_says_timeserver_off_too(card, client):
    gps_on(card)
    card.state_value["timeserver"]["switch"] = True
    r = client.post("/gps/switch", data={"to": "off"})
    assert card.named("gps") == [("gps", "off")]
    assert "The time server was switched off too." in text_of(r)


def test_gps_off_alone_has_no_extra_notice(card, client):
    gps_on(card)
    r = client.post("/gps/switch", data={"to": "off"})
    assert "switched off too" not in text_of(r)


def test_timeserver_on_says_gps_on_too(card, client):
    r = client.post("/timeserver/switch", data={"to": "on"})
    assert card.named("gps") == [("gps", "timeserver-on")]
    assert "GPS was switched on too." in text_of(r)


def test_timeserver_off(card, client):
    card.state_value["timeserver"]["switch"] = True
    client.post("/timeserver/switch", data={"to": "off"})
    assert card.named("gps") == [("gps", "timeserver-off")]


def test_bad_choice_refused(card, client):
    assert client.post("/gps/switch", data={"to": "maybe"}).status_code == 400
    assert client.post("/timeserver/switch", data={}).status_code == 400
    assert card.named("gps") == []


def test_switch_refusal_shown(card, client):
    card.results["gps"] = Result(False, "", "gps: no way")
    assert "gps: no way" in text_of(client.post("/gps/switch", data={"to": "on"}))


def test_gps_tab_leads_to_main_when_off(card, client):
    # As the Update tab's and Tailscale's: a switched-off feature's addresses
    # lead to the Main page, and nothing is done.
    for r in (client.get("/gps"), client.post("/gps/port", data={"port": "none"})):
        assert r.status_code == 303 and r.headers["Location"].endswith("/")
    assert card.named("gps_port") == []


def test_gps_tab_lists_sources_and_qmx_hint(card, client):
    gps_on(card, [PA, UB, QM], PA, lat=41.12345, lon=-81.23456)
    r = client.get("/gps")
    t = text_of(r)
    assert r.status_code == 200 and 'href="/gps"' in r.get_data(as_text=True)
    assert "PA1010D (I2C, GPIO 5/6)" in t and "u-blox 7 (USB)" in t and "no signal" in t
    assert "3D fix · EN91" in t and "41.12345 N 81.23456 W" in t
    assert "set the QMX+ to stream NMEA to USB 2" in t


def test_gps_tab_says_gpsd_not_answering(card, client):
    gps_on(card, answered=False)
    assert "gpsd is not answering yet" in text_of(client.get("/gps"))


def port(path, device):
    return {"path": path, "label": path.rsplit("/", 1)[-1][:40], "present": True, "device": device}


def test_port_choice_hides_radio_ports(card, client):
    other = "/dev/serial/by-id/usb-FTDI_other-if00-port0"
    ublox = "/dev/serial/by-id/usb-u-blox_AG_-_www.u-blox.com_u-blox_7-if00"
    qmx_gps = "/dev/serial/by-id/usb-QRP_Labs_QMX_Transceiver-if02"
    qmx_cat = "/dev/serial/by-id/usb-QRP_Labs_QMX_Transceiver-if00"
    bridge = "/dev/serial/by-id/usb-FTDI_bridge-if00-port0"
    cat_alias = "/dev/serial/by-path/platform-3f980000.usb-usb-0:1.1:1.0-port0"
    hat = "/dev/serial/by-path/platform-spi-ttySC0"
    # the Pi's own serial port, should a by-path name ever lead to it
    pi_serial = "/dev/serial/by-path/platform-3f215040.serial"
    pi_uart = "/dev/serial/by-path/platform-fe201000.serial"
    card.state_value["ports"] = [port(pi_serial, "/dev/ttyS0"), port(pi_uart, "/dev/ttyAMA0"),
        port(CAT, "/dev/ttyUSB0"), port(GPS, "/dev/ttyUSB1"), port(other, "/dev/ttyUSB2"),
        port(ublox, UB["path"]), port(qmx_gps, QM["path"]), port(qmx_cat, "/dev/ttyACM2"),
        port(bridge, "/dev/ttyUSB3"), port(cat_alias, "/dev/ttyUSB0"), port(hat, "/dev/ttySC0")]
    card.state_value["tci"].update(cat_device=GPS, chosen=True)
    # card-state's list of every radio's port: as saved, and the device it leads to
    gps_on(card, [UB, QM], radio_ports=[CAT, "/dev/ttyUSB0", GPS, "/dev/ttyUSB1", bridge, "/dev/ttyUSB3"])
    t = client.get("/gps").get_data(as_text=True)
    sel = t[t.index("<select"):t.index("</select>")]
    assert other in sel
    for gone in (CAT, GPS, ublox, qmx_gps, qmx_cat, bridge, cat_alias, hat, pi_serial, pi_uart):
        assert gone not in sel, gone
    assert 'value="none"' in sel


def test_port_choice_without_devices_still_hides_radio_ports(card, client):
    # A state from before card-state gave devices: the paths are compared.
    other = "/dev/serial/by-id/usb-FTDI_other-if00-port0"
    card.state_value["ports"].append({"path": other, "label": "FTDI other", "present": True})
    card.state_value["tci"].update(cat_device=GPS, chosen=True)
    gps_on(card, [UB])
    sel = client.get("/gps").get_data(as_text=True)
    sel = sel[sel.index("<select"):sel.index("</select>")]
    assert other in sel and CAT not in sel and GPS not in sel


def test_port_choice_keeps_the_chosen_port(card, client):
    other = "/dev/serial/by-id/usb-FTDI_other-if00-port0"
    card.state_value["ports"].append({"path": other, "label": "FTDI other", "present": True})
    gps_on(card, port=other)
    t = client.get("/gps").get_data(as_text=True)
    assert 'value="%s" selected' % other in t


def test_port_saved(card, client):
    gps_on(card)
    client.post("/gps/port", data={"port": "none"})
    assert card.named("gps_port") == [("gps_port", "none")]


def test_port_refusal_shown(card, client):
    gps_on(card)
    card.results["gps_port"] = Result(False, "", "gps: that is a radio's port")
    r = client.post("/gps/port", data={"port": CAT})
    assert "gps: that is a radio's port" in text_of(r)
    assert "A GPS port" in text_of(r)


def test_main_page_with_gpsd_down(card, client):
    gps_on(card, answered=False)
    r = client.get("/")
    assert r.status_code == 200 and "no fix yet" in text_of(r)


def test_reboot_note_when_not_boot_ready(card, client):
    gps_on(card, boot_ready=False)
    t = text_of(client.get("/gps"))
    assert "PPS and the I2C bus need a reboot" in t
    assert "serial and PPS" not in t and "Pi serial" not in t and "GPIO 14" not in t
    gps_on(card, boot_ready=True)
    assert "need a reboot" not in text_of(client.get("/gps"))


def synced(card, refid, offset=0.000002):
    gps_on(card)
    card.state_value["timeserver"] = {"switch": True, "tracking": {
        "synced": True, "refid": refid, "stratum": 1, "offset": offset}}


def test_timeserver_gps_refids_without_pps(card, client):
    # gps chrony-conf names gpsd's NMEA shared-memory units GPS<unit>, and
    # the I2C feeders' own units I2C<bus>.
    for refid in ("GPS0", "GPS2", "GPS8", "I2C1", "I2C3"):
        synced(card, refid)
        t = text_of(client.get("/"))
        assert "Time server is On · from GPS" in t and "from GPS (PPS)" not in t
        assert "stratum" not in t
        assert "from GPS · offset 0.000002 s" in text_of(client.get("/gps"))


def test_timeserver_row_lines_by_refid():
    def line(refid):
        return timeserver_row({"timeserver": {"switch": True, "tracking": {
            "synced": True, "refid": refid, "stratum": 1, "offset": 0.0}}})["line"]
    assert line("PPS") == "from GPS (PPS)"
    assert line("GPS0") == "from GPS"
    assert line("GPS8") == "from GPS"
    # The I2C feeders' own units (gps.sh chrony-conf): bus 1 and bus 3.
    assert line("I2C1") == "from GPS"
    assert line("I2C3") == "from GPS"
    # Not the card's GPS: an NTP server, a refid of another form, the port
    # names of the earlier per-device sockets, a bus with no feeder.
    for other in ("GPSX", "GPS", "GPS0x", "192.168.1.10", "ACM0", "USB1", "SER0", "AMA0",
                  "I2C2", "I2C", "I2C33", ""):
        assert line(other) == "synchronised, stratum 1", other


def test_timeserver_other_refid_falls_back(card, client):
    synced(card, "ABCD")
    assert "synchronised, stratum 1" in text_of(client.get("/"))
    synced(card, "192.168.1.10")
    assert "synchronised, stratum 1" in text_of(client.get("/"))


def test_tab_time_line_with_pps(card, client):
    synced(card, "PPS")
    assert "from GPS, with PPS · offset 0.000002 s" in text_of(client.get("/gps"))


def test_using_line_without_fix_mode(card, client):
    odd = dict(PA, mode=1)
    gps_on(card, [odd], odd)
    t = text_of(client.get("/gps"))
    assert "PA1010D (I2C, GPIO 5/6) · no fix" in t and "0D fix" not in t and "1D fix" not in t
