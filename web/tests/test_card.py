"""Tests for link705web.card: how the web program runs the helpers.

The helpers here are small shell scripts in a temporary folder, and "sudo" is
left out (sudo=()), so nothing runs as root and no real helper is touched.
"""
import json
import time

import pytest

from link705web.card import TIMED_OUT, Card, CardError, Result


def helper(directory, name, body):
    p = directory / name
    p.write_text("#!/bin/sh\n" + body)
    p.chmod(0o755)
    return p


@pytest.fixture
def lib(tmp_path):
    d = tmp_path / "lib"
    d.mkdir()
    return d


@pytest.fixture
def card(lib):
    return Card(helper_dir=str(lib), sudo=())


def test_arguments_are_passed_as_they_are(lib, card, tmp_path):
    out = tmp_path / "args"
    for name in ("set-mode", "power", "wifi", "radio-save", "qft8-fetch", "find-ports", "tci-save", "update"):
        helper(lib, name, 'for a in "$@"; do printf "%%s|" "$a"; done > "%s.%s"\n' % (out, name))
    assert card.set_mode("bridge; reboot") == Result(True, "", "")
    assert (tmp_path / "args.set-mode").read_text() == "bridge; reboot|"
    card.power("reboot")
    assert (tmp_path / "args.power").read_text() == "reboot|"
    card.wifi_forget("11111111-2222-3333-4444-555555555555")
    assert (tmp_path / "args.wifi").read_text() == "forget|11111111-2222-3333-4444-555555555555|"
    card.radio_save("tx500mp", "/dev/serial/by-id/a b", 9600)
    assert (tmp_path / "args.radio-save").read_text() == "tx500mp|/dev/serial/by-id/a b|9600|"
    card.tci_save("tx500mp@/dev/ttySC0")
    assert (tmp_path / "args.tci-save").read_text() == "tx500mp@/dev/ttySC0|"
    card.tci_save("auto")
    assert (tmp_path / "args.tci-save").read_text() == "auto|"
    card.qft8_fetch()
    assert (tmp_path / "args.qft8-fetch").read_text() == "start|"
    card.qft8_check()
    assert (tmp_path / "args.qft8-fetch").read_text() == "check|"
    card.qft8_back()
    assert (tmp_path / "args.qft8-fetch").read_text() == "back|"
    card.update_check()
    assert (tmp_path / "args.update").read_text() == "check|"
    card.update_start()
    assert (tmp_path / "args.update").read_text() == "start|"
    card.find_ports()
    assert (tmp_path / "args.find-ports").read_text() == ""
    card.qft8_remove()
    assert (tmp_path / "args.qft8-fetch").read_text() == "start-remove|"
    helper(lib, "factory-reset", 'for a in "$@"; do printf "%%s|" "$a"; done > "%s.factory-reset"\n' % out)
    card.factory_reset()
    assert (tmp_path / "args.factory-reset").read_text() == "RESET|"


def test_wifi_scan_runs_wifi_scan_with_no_input(lib, card, tmp_path):
    helper(lib, "wifi", 'printf "%%s|" "$@" > "%s/args"; cat > "%s/stdin"\n' % (tmp_path, tmp_path))
    assert card.wifi_scan() == Result(True, "", "")
    assert (tmp_path / "args").read_text() == "scan|"
    assert (tmp_path / "stdin").read_text() == ""


def test_sudo_comes_first(lib, tmp_path):
    fake_sudo = helper(lib, "fake-sudo", 'printf "%s|" "$@"\n')
    card = Card(helper_dir=str(lib), sudo=(str(fake_sudo), "-n"))
    r = card.set_mode("standby")
    assert r.out == "-n|%s/set-mode|standby|" % lib


def test_password_goes_to_standard_input_only(lib, card, tmp_path):
    helper(lib, "wifi", 'IFS= read -r p; printf "%%s\\n" "$p" > "%s/stdin"; '
                        'printf "%%s|" "$@" > "%s/args"; env > "%s/env"\n' % (tmp_path, tmp_path, tmp_path))
    assert card.wifi_save("HomeWiFi", "correct horse").ok
    assert (tmp_path / "stdin").read_text() == "correct horse\n"
    assert (tmp_path / "args").read_text() == "save|HomeWiFi|"
    assert "correct horse" not in (tmp_path / "env").read_text()
    card.ap_save("Link-705", "abcdefgh")
    assert (tmp_path / "stdin").read_text() == "abcdefgh\n"
    assert (tmp_path / "args").read_text() == "ap-save|Link-705|"


def test_bridge_password_set_and_show(lib, card, tmp_path):
    helper(lib, "bridge-password",
           'if [ "$1" = set ]; then IFS= read -r p; printf "%s\\n" "$p"; else echo shown; fi\n')
    assert card.bridge_password("set", "my-own-pass-1") == Result(True, "my-own-pass-1\n", "")
    assert card.bridge_password("show") == Result(True, "shown\n", "")


def test_a_password_on_two_lines_is_refused_without_running(lib, card, tmp_path):
    helper(lib, "wifi", 'touch "%s/ran"\n' % tmp_path)
    r = card.wifi_save("HomeWiFi", "correct\nhorse")
    assert not r.ok and "one line" in r.err
    assert not (tmp_path / "ran").exists()


def test_failure_gives_its_message(lib, card):
    helper(lib, "set-mode", 'echo "set-mode: another action is in progress; try again in a moment" >&2; exit 1\n')
    r = card.set_mode("bridge")
    assert r == Result(False, "", "set-mode: another action is in progress; try again in a moment\n")


def test_output_that_is_not_utf8_is_replaced(lib, card):
    helper(lib, "find-ports", "printf 'cat \\377\\n'\n")
    assert card.find_ports().out == "cat �\n"


def test_missing_helper_is_a_failure(card):
    r = card.power("reboot")
    assert not r.ok and r.err


def test_timeout_leaves_the_helper_running(lib, card, tmp_path):
    done = tmp_path / "done"
    helper(lib, "power", 'sleep 1; touch "%s"\n' % done)
    card.TIMEOUT = 0.2
    t = time.time()
    assert card.power("reboot") == Result(False, "", "timed out")
    assert time.time() - t < 0.9
    for _ in range(50):
        if done.exists():
            break
        time.sleep(0.1)
    assert done.exists(), "the helper was stopped"


def test_timeouts():
    card = Card()
    assert (card.TIMEOUT, card.PASSWORD_TIMEOUT, card.STATE_TIMEOUT) == (60, 240, 15)
    # The factory reset: its other steps may take up to 240 seconds, and two
    # fstrim calls of at most 60 each come after them; 420 leaves 180 more.
    assert card.RESET_TIMEOUT == 420


def test_state(lib, card, tmp_path):
    helper(lib, "card-state", 'for a in "$@"; do printf "%%s|" "$a"; done > "%s/args"; echo \'{"card": "ro"}\'\n' % tmp_path)
    assert card.state() == {"card": "ro"}
    assert (tmp_path / "args").read_text() == ""
    card.state(clear_failed=True)
    assert (tmp_path / "args").read_text() == "--clear-failed|"


@pytest.mark.parametrize("body", [
    "exit 1\n",
    "echo '{not json'\n",
    "echo '[1, 2]'\n",
])
def test_state_errors(lib, card, body):
    helper(lib, "card-state", body)
    with pytest.raises(CardError):
        card.state()


def test_state_timeout(lib, card):
    helper(lib, "card-state", "sleep 1; echo '{}'\n")
    card.STATE_TIMEOUT = 0.2
    with pytest.raises(CardError):
        card.state()


def test_state_json_is_read_as_utf8(lib, card):
    helper(lib, "card-state", "echo '%s'\n" % json.dumps({"n": "café"}, ensure_ascii=False))
    assert card.state() == {"n": "café"}


def test_a_nul_byte_is_refused_without_running(lib, card, tmp_path):
    helper(lib, "wifi", 'touch "%s/ran"\n' % tmp_path)
    helper(lib, "set-mode", 'touch "%s/ran"\n' % tmp_path)
    for r in (card.wifi_save("Home\0WiFi", "correct horse"),
              card.wifi_save("HomeWiFi", "correct\0horse"),
              card.wifi_forget("x\0y"),
              card.set_mode("bridge\0")):
        assert not r.ok and "NUL" in r.err
    assert not (tmp_path / "ran").exists()


def test_popen_value_error_is_a_failure(card, monkeypatch):
    import subprocess

    def boom(*a, **k):
        raise ValueError("embedded null byte")
    monkeypatch.setattr(subprocess, "Popen", boom)
    r = card.power("reboot")
    assert not r.ok and "cannot be run" in r.err


def test_qft8_back_has_the_time_of_the_bridge_password(card):
    seen = []
    card._run = lambda name, *args, **kw: seen.append((name, args, kw.get("timeout")))
    card.qft8_back()
    card.qft8_check()
    assert seen == [("qft8-fetch", ("back",), Card.PASSWORD_TIMEOUT), ("qft8-fetch", ("check",), None)]
    assert Card.PASSWORD_TIMEOUT == 240


def test_remove_starts_the_removal_and_the_factory_reset_has_a_time_of_its_own(card):
    seen = []
    card._run = lambda name, *args, **kw: seen.append((name, args, kw.get("timeout")))
    card.qft8_remove()
    card.factory_reset()
    assert seen == [("qft8-fetch", ("start-remove",), None), ("factory-reset", ("RESET",), 420)]


def test_ssh_login_runs_the_helper_with_the_action_and_no_input(lib, card, tmp_path):
    out = tmp_path / "seen"
    helper(lib, "ssh-login", 'printf "%%s|" "$@" > %s\ncat >> %s\necho Abcd-Efgh-jkmn-2345\n' % (out, out))
    r = card.ssh_login("generate")
    assert r.ok and r.out == "Abcd-Efgh-jkmn-2345\n"
    assert out.read_text() == "generate|"


def test_the_factory_reset_takes_no_word_from_the_caller():
    import inspect
    assert list(inspect.signature(Card.factory_reset).parameters) == ["self"]


def test_sound_list_and_tx_level_arguments(lib, card, tmp_path):
    helper(lib, "sound", 'for a in "$@"; do printf "%%s|" "$a"; done > "%s/args"; cat > "%s/stdin"; echo "[]"\n'
           % (tmp_path, tmp_path))
    assert card.sound_list() == Result(True, "[]\n", "")
    assert (tmp_path / "args").read_text() == "list|"
    assert (tmp_path / "stdin").read_text() == ""
    card.sound_tx_level(85)
    assert (tmp_path / "args").read_text() == "tx-level|85|"
    assert (tmp_path / "stdin").read_text() == ""


def test_sound_set_sends_the_card_as_an_argument_and_the_lines_on_standard_input(lib, card, tmp_path):
    helper(lib, "sound", 'for a in "$@"; do printf "%%s|" "$a"; done > "%s/args"; cat > "%s/stdin"\n'
           % (tmp_path, tmp_path))
    lines = ["Speaker\t0\tplayback\t80", "Mic 'x' $(id)\t0\tcapture-switch\toff"]
    assert card.sound_set("Device", lines).ok
    assert (tmp_path / "args").read_text() == "set|Device|"
    assert (tmp_path / "stdin").read_text() == "Speaker\t0\tplayback\t80\nMic 'x' $(id)\t0\tcapture-switch\toff\n"


@pytest.mark.parametrize("lines", [["Mic\t0\tcapture\t5\nSpeaker\t0\tplayback\t9"], ["Mic\r\t0\tcapture\t5"],
                                   ["Mic\0\t0\tcapture\t5"]])
def test_a_sound_change_that_is_not_one_line_is_refused_without_running(lib, card, tmp_path, lines):
    helper(lib, "sound", 'touch "%s/ran"\n' % tmp_path)
    r = card.sound_set("Device", lines)
    assert not r.ok and r.err
    assert not (tmp_path / "ran").exists()


def test_tailscale_has_no_removal_and_start_remove_is_refused_before_sudo(lib, tmp_path):
    from link705web.card import TAILSCALE_VERBS
    assert TAILSCALE_VERBS == ("on", "off", "connect", "check", "start-install")
    seen = tmp_path / "sudo-ran"
    fake_sudo = helper(tmp_path, "fake-sudo", ': > "%s"\n' % seen)
    helper(lib, "tailscale", "exit 0\n")
    card = Card(helper_dir=str(lib), sudo=(str(fake_sudo), "-n"))
    for verb in ("start-remove", "remove"):
        assert card.tailscale(verb).ok is False
    assert not seen.exists()


def test_tcibridge_runs_its_four_verbs_and_refuses_the_rest_before_sudo(lib, tmp_path):
    from link705web.card import TCIBRIDGE_VERBS
    assert TCIBRIDGE_VERBS == ("start-install", "remove", "use-link705", "use-tcibridge")
    seen = tmp_path / "sudo-ran"
    fake_sudo = helper(tmp_path, "fake-sudo", 'shift 2; printf "%%s\\n" "$*" >> "%s"\n' % seen)
    helper(lib, "tcibridge", "exit 0\n")
    card = Card(helper_dir=str(lib), sudo=(str(fake_sudo), "-n"))
    for verb in ("run-install", "save", "reset", "", "remove; reboot"):
        assert card.tcibridge(verb).ok is False
    assert not seen.exists()
    for verb in TCIBRIDGE_VERBS:
        assert card.tcibridge(verb).ok is True
    assert seen.read_text().split() == list(TCIBRIDGE_VERBS)


def test_tcibridge_that_takes_too_long_is_left_to_finish(lib, card):
    helper(lib, "tcibridge", "sleep 2\n")
    card.DETECT_TIMEOUT = 0.2
    assert card.tcibridge("use-tcibridge") == Result(False, "", "timed out")


def test_tci_detect_runs_detect_again_and_no_radio_found_is_not_a_failure(lib, card, tmp_path):
    out = tmp_path / "args"
    helper(lib, "tci-detect", 'for a in "$@"; do printf "%%s|" "$a"; done > "%s"\nexit 3\n' % out)
    assert card.DETECT_TIMEOUT == 120
    assert card.tci_detect().ok is True            # exit 3: no radio found, the pages say so
    assert out.read_text() == "--again|"


def test_tci_detect_failure_is_a_failure(lib, card):
    helper(lib, "tci-detect", "echo broke >&2\nexit 1\n")
    r = card.tci_detect()
    assert r.ok is False and "broke" in r.err


def test_tci_detect_that_takes_too_long_is_left_to_finish(lib, card):
    helper(lib, "tci-detect", "sleep 2\n")
    card.DETECT_TIMEOUT = 0.2
    assert card.tci_detect() is TIMED_OUT


def test_set_mode_tci_may_take_as_long_as_detection_the_others_keep_the_usual_timeout(card, monkeypatch):
    seen = []
    monkeypatch.setattr(Card, "_run", lambda self, name, *a, **kw: seen.append((name, a, kw.get("timeout"))))
    card.set_mode("tci")
    card.set_mode("bridge")
    assert seen == [("set-mode", ("tci",), 120), ("set-mode", ("bridge",), None)]


def test_gps_verbs_are_exactly_four_and_others_are_refused_before_sudo(lib, tmp_path):
    from link705web.card import GPS_VERBS
    assert GPS_VERBS == ("on", "off", "timeserver-on", "timeserver-off")
    seen = tmp_path / "sudo-ran"
    fake_sudo = helper(tmp_path, "fake-sudo", ': > "%s"\n' % seen)
    helper(lib, "gps", "exit 0\n")
    card = Card(helper_dir=str(lib), sudo=(str(fake_sudo), "-n"))
    for verb in ("port", "known", "devices", "hotplug", "chrony-conf", "i2c-ok", "", "on off", "ON", "on;id"):
        assert card.gps(verb).ok is False
    assert not seen.exists()
    assert card.gps("timeserver-on").ok is True
    assert seen.exists()


def test_gps_runs_the_helper_with_the_verb_alone(lib, card, tmp_path):
    helper(lib, "gps", 'for a in "$@"; do printf "%%s|" "$a"; done > "%s/args"\n' % tmp_path)
    for verb in ("on", "off", "timeserver-on", "timeserver-off"):
        assert card.gps(verb).ok
        assert (tmp_path / "args").read_text() == verb + "|"


def test_gps_port_passes_the_path_as_one_argument(lib, card, tmp_path):
    helper(lib, "gps", 'for a in "$@"; do printf "%%s|" "$a"; done > "%s/args"\n' % tmp_path)
    assert card.gps_port("/dev/serial/by-id/usb-u-blox a b; reboot").ok
    assert (tmp_path / "args").read_text() == "port|/dev/serial/by-id/usb-u-blox a b; reboot|"


def test_gps_port_with_a_nul_byte_is_refused_without_running(lib, card, tmp_path):
    helper(lib, "gps", 'touch "%s/ran"\n' % tmp_path)
    assert card.gps_port("/dev/x\0y").ok is False
    assert not (tmp_path / "ran").exists()


def test_the_sudo_rule_names_the_six_update_verbs_and_no_bare_update():
    from pathlib import Path
    text = (Path(__file__).resolve().parents[2] / "deploy" / "link705-web.sudoers").read_text()
    rules = [l.strip() for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")]
    prefix = "link705web ALL=(root) NOPASSWD: /usr/local/lib/link705/update"
    assert [r for r in rules if "/update" in r] == [
        prefix + " " + verb for verb in ("check", "start", "on", "off", "betas-on", "betas-off")]
