"""The folders, the settings files and the environment a launcher is given."""
import os
import re
import shlex
import shutil
import stat
import subprocess
import sys

import pytest
from conftest import ROOT

from link705station import paths as P
from link705station import system

EXAMPLES = {"tci.env": ROOT / "deploy" / "tci.env.example",
            "varanny.env": ROOT / "deploy" / "varanny.env.example",
            "station.conf": ROOT / "packaging" / "common" / "station.conf"}

# The shell launchers of the installed tree (the design, "The installed tree").
STAGED = ("tci-run", "tci-lib", "tci-precheck", "varanny-run", "varanny-modem",
          "varanny-cat", "varanny-precheck")


@pytest.fixture(autouse=True)
def this_computer(monkeypatch):
    monkeypatch.setattr(system, "host_name", lambda: "Shack")


def with_defaults(home, kind="deb"):
    (home / "share" / "kind").write_text(kind + "\n")
    (home / "share" / "defaults").mkdir(exist_ok=True)
    for name, source in EXAMPLES.items():
        shutil.copy(source, home / "share" / "defaults" / name)
    return home


def opened(home, tmp_path, kind="deb"):
    return P.open_paths(with_defaults(home, kind), tmp_path / "settings", tmp_path / "run")


def mode_of(path):
    return stat.S_IMODE(os.stat(path).st_mode)


def test_missing_files_are_made_from_the_defaults(home, tmp_path):
    old = os.umask(0o022)
    try:
        paths = opened(home, tmp_path)
    finally:
        os.umask(old)
    assert paths.kind == "deb"
    assert mode_of(paths.settings) == mode_of(paths.run) == 0o700
    for name, source in EXAMPLES.items():
        assert (paths.settings / name).read_bytes() == source.read_bytes()
    assert (paths.settings / "mode").read_text() == "standby\n"
    for name in (*EXAMPLES, "mode"):
        assert mode_of(paths.settings / name) == 0o600
    assert sorted(p.name for p in paths.settings.iterdir()) == sorted([*EXAMPLES, "mode"])


def test_a_folder_that_is_open_to_others_is_closed(home, tmp_path):
    (tmp_path / "settings").mkdir(mode=0o755)
    assert mode_of(opened(home, tmp_path).settings) == 0o700


def test_a_file_that_is_there_is_left_alone(home, tmp_path):
    (tmp_path / "settings").mkdir()
    (tmp_path / "settings" / "tci.env").write_text("TCI_PORT=1234\n")
    (tmp_path / "settings" / "mode").write_text("tci\n")
    paths = opened(home, tmp_path)
    assert (paths.settings / "tci.env").read_text() == "TCI_PORT=1234\n"
    assert (paths.settings / "mode").read_text() == "tci\n"


def test_a_kind_that_is_none_of_the_three_is_refused(home, tmp_path):
    with pytest.raises(ValueError):
        opened(home, tmp_path, "rpm")


def test_the_code_defaults_are_those_of_the_files_shipped():
    for name, source in EXAMPLES.items():
        assert P.DEFAULTS[name] == P.read_settings(source)


def test_a_key_missing_in_an_older_file_has_its_default(home, tmp_path):
    paths = opened(home, tmp_path)
    (paths.settings / "tci.env").write_text("")
    (paths.settings / "varanny.env").write_text("VARANNY_CALL=K1ABC\n")
    env = P.launcher_env(paths, "varanny")
    assert env["TCI_PORT"] == "40001"
    assert env["VARANNY_CALL"] == "K1ABC"
    assert env["VARANNY_PORT"] == "8273"


def test_a_linked_settings_folder_works(home, tmp_path):
    (tmp_path / "dotfiles").mkdir()
    (tmp_path / ".config").symlink_to(tmp_path / "dotfiles")
    typed = tmp_path / ".config" / "link705"
    paths = P.open_paths(with_defaults(home), typed, typed / "run")
    P.write_whole(paths.settings / "radio.json",
                  '{"rig_model": 2060, "serial_port": "/dev/x", "baud_rate": 9600}\n')

    def check(file):
        return subprocess.run([sys.executable, "-I", ROOT / "deploy" / "helpers" / "radio-config.py",
                               "check", str(file)], capture_output=True, text=True)

    done = check(paths.settings / "radio.json")
    assert done.returncode == 0, done.stderr
    assert '"rig_model": 2060' in done.stdout
    # Through the link itself radio-config refuses the same file.
    assert check(os.path.abspath(typed / "radio.json")).returncode == 1


def test_write_whole_replaces_the_file_with_the_mode_asked(tmp_path):
    target = tmp_path / "file"
    target.write_text("old")
    target.chmod(0o644)
    P.write_whole(target, "new\n")
    assert target.read_text() == "new\n" and mode_of(target) == 0o600
    P.write_whole(target, "open\n", 0o644)
    assert mode_of(target) == 0o644


@pytest.mark.parametrize("failing", ["fsync", "replace"])
def test_write_whole_leaves_the_old_file_when_it_fails(tmp_path, monkeypatch, failing):
    target = tmp_path / "file"
    target.write_text("old")

    def full(*args, **kwargs):
        raise OSError("no space")

    monkeypatch.setattr(os, failing, full)
    with pytest.raises(OSError):
        P.write_whole(target, "new")
    assert target.read_text() == "old"
    assert list(tmp_path.iterdir()) == [target]


def test_settings_are_read_as_text_and_never_run(tmp_path):
    file = tmp_path / "x.env"
    file.write_text('# A=comment\n; B=comment\n\nA=1\n  B = not a key\n  C=" two words "\r\n'
                    "D='$(touch /nowhere)'\nA=last\nno equals\nE=\n=nothing\nF=a=b # c\n")
    assert P.read_settings(file) == {"A": "last", "C": " two words ", "D": "$(touch /nowhere)",
                                     "E": "", "F": "a=b # c"}
    assert P.read_settings(tmp_path / "missing") == {}


def test_bytes_that_are_no_text_do_not_stop_the_reading_or_the_merge(tmp_path):
    file = tmp_path / "x.env"
    file.write_bytes(b"# \xff\nA=1\nB=\x00\nC=2\r\n")
    assert P.read_settings(file) == {"A": "1", "C": "2"}
    P.merge_settings(file, {"A": "3"})
    assert file.read_bytes() == b"# \xff\nA=3\nB=\x00\nC=2\r\n"


def test_merge_keeps_comments_and_other_keys(tmp_path):
    file = tmp_path / "x.env"
    file.write_text("# VARANNY_CALL=in a comment\nVARANNY_CALL=OLD\n\nPORT=1\n"
                    "VARANNY_CALL=SECOND")
    file.chmod(0o644)
    P.merge_settings(file, {"VARANNY_CALL": "K1ABC", "NEW": "yes"})
    assert file.read_text() == ("# VARANNY_CALL=in a comment\nVARANNY_CALL=K1ABC\n\n"
                                "PORT=1\nNEW=yes\n")
    assert mode_of(file) == 0o600


def test_merge_makes_a_missing_file_and_takes_no_second_line_in_a_value(tmp_path):
    file = tmp_path / "x.env"
    P.merge_settings(file, {"A": "1"})
    assert file.read_text() == "A=1\n"
    with pytest.raises(ValueError):
        P.merge_settings(file, {"A": "1\nB=2"})
    assert file.read_text() == "A=1\n"


def callers_shell(monkeypatch, tmp_path):
    for name in list(os.environ):
        monkeypatch.delenv(name)
    for name, value in {"PATH": "/usr/bin:/bin", "HOME": str(tmp_path), "USER": "op",
                        "LANG": "C.UTF-8", "TMPDIR": "/tmp", "XDG_RUNTIME_DIR": "/run/user/1"}.items():
        monkeypatch.setenv(name, value)


def table(paths):
    h, s, r = paths.home, paths.settings, paths.run
    return {
        "LINK705_LIB": f"{h}/lib", "LINK705_SHARE": f"{h}/share",
        "LINK705_RADIO_FILE": f"{s}/radio.json", "TCI_RADIOS": f"{h}/share/radios",
        "TCI_ENV_FILE": f"{s}/tci.env", "VARANNY_ENV_FILE": f"{s}/varanny.env",
        "TCI_SERVING": f"{r}/tci/serving", "VARANNY_RUN_DIR": f"{r}/varanny",
        "TCI_PYTHON": sys.executable, "TCI_PYDIR": f"{h}/lib/tci",
        "TCI_RIGCTLD": f"{h}/lib/hamlib/rigctld", "TCI_RIGCTL": f"{h}/lib/hamlib/rigctl",
        "TCI_BENCHPROBE": f"{h}/bin/benchprobe", "VARANNY_BIN": f"{h}/bin/varanny",
        "XARA_BIN": f"{h}/bin/xara", "VARANNY_KEYING_DIR": f"{s}/xara/keying-hf",
        "LINK705_NAME": "Shack",
    }


CALLERS = {"PATH", "HOME", "USER", "LANG", "TMPDIR", "XDG_RUNTIME_DIR"}


def test_launcher_env_deb(home, tmp_path, monkeypatch):
    callers_shell(monkeypatch, tmp_path)
    paths = opened(home, tmp_path)
    env = P.launcher_env(paths, "tci")
    assert env == {**{k: os.environ[k] for k in CALLERS}, **P.DEFAULTS["tci.env"], **table(paths)}
    both = P.launcher_env(paths, "varanny")
    assert both == {**env, **P.DEFAULTS["varanny.env"]}


def test_launcher_env_mac(home, tmp_path, monkeypatch):
    callers_shell(monkeypatch, tmp_path)
    (home / "tools").mkdir()
    (home / "python" / "bin").mkdir(parents=True)
    paths = opened(home, tmp_path, "mac")
    env = P.launcher_env(paths, "tci")
    want = {**{k: os.environ[k] for k in CALLERS}, **P.DEFAULTS["tci.env"], **table(paths),
            "PATH": f"{paths.home}/tools:{paths.home}/python/bin:/usr/bin:/bin",
            "XARA_AUDIO": "coreaudio", "LINK705_SOUNDS": f"{paths.run}/sounds",
            "LINK705_NETWORKS": f"{paths.run}/networks"}
    assert env == want


def test_the_owners_settings_reach_the_launcher_and_the_station_has_the_last_word(home, tmp_path):
    paths = opened(home, tmp_path)
    (paths.settings / "tci.env").write_text("TCI_PORT=5000\nTCI_BIND=127.0.0.1\nTCI_RIGCTLD=/x\n")
    env = P.launcher_env(paths, "tci")
    assert env["TCI_PORT"] == "5000" and env["TCI_BIND"] == "127.0.0.1"
    assert env["TCI_RIGCTLD"] == f"{paths.home}/lib/hamlib/rigctld"
    assert "VARANNY_CALL" not in env


def test_nothing_of_the_callers_shell_reaches_a_launcher(home, tmp_path, monkeypatch):
    stray = {"PYTHONPATH": "/x", "TCI_RIGCTLD": "/x/rigctld", "LINK705_NETWORKS": "/x/nets",
             "CAT_DEVICE": "/dev/ttyUSB0", "XARA_AUDIO": "coreaudio", "TCI_BIND": "0.0.0.0",
             "LC_ALL": "C"}
    for name, value in stray.items():
        monkeypatch.setenv(name, value)
    paths = opened(home, tmp_path)
    for service in ("tci", "varanny"):
        env = P.launcher_env(paths, service)
        assert env["TCI_RIGCTLD"] == f"{paths.home}/lib/hamlib/rigctld"
        assert not set(env) & (set(stray) - {"TCI_RIGCTLD"})


def test_every_override_the_launchers_read_is_set(home, tmp_path):
    env = P.launcher_env(opened(home, tmp_path), "varanny")
    read = set()
    for name in STAGED:
        text = (ROOT / "deploy" / "helpers" / f"{name}.sh").read_text()
        read |= set(re.findall(r"\$\{([A-Z0-9_]+):?[-=]/", text))
    assert {"TCI_ENV_FILE", "VARANNY_KEYING_DIR", "XARA_BIN"} <= read
    # LINK705_NAME makes the bridge's settings file unused.
    assert read - set(env) - {"VARANNY_BRIDGE_ENV"} == set()


VARANNY_FORMS = (
    '# VARANNY_CALL=N0CALL\n'
    'VARANNY_CALL="K1ABC"\n'
    'VARANNY_PORT=8274\r\n'
    '  VARA_PORT=9999\n'
    'VARANNY_RIG_PORT=\n'
    "XARA_UI_PORT='8086'\n"
    'XARA_HF_BANDWIDTH= 500 \n'
    'XARA_DRIVE_DB=-10\t\n'
    'XARA_REGISTERED=yes\n'
    'XARA_REGISTERED=no\n'
    'vara_port=1\n'
    'VARA PORT=2\n'
    'OTHER="a=b" # c\n'
    'XARA_NO_LINE_END=x'
)


def bash(script, env, *args):
    """The environment a bash script leaves."""
    done = subprocess.run(["bash", "-c", script + "\nenv -0", "bash", *map(str, args)],
                          env=env, capture_output=True, check=True)
    assert done.stderr == b""
    return dict(item.split("=", 1) for item in done.stdout.decode().split("\0") if item)


def shell_function(file, name):
    """The text of a function of a launcher."""
    text = (ROOT / "deploy" / "helpers" / file).read_text()
    return re.search(rf"^{name}\(\) \{{.*?^\}}$", text, re.M | re.S).group(0)


TCI_LIB = shlex.quote(str(ROOT / "deploy" / "helpers" / "tci-lib.sh"))


def test_varanny_env_is_read_as_the_launchers_shell_reads_it(tmp_path):
    file = tmp_path / "varanny.env"
    file.write_bytes(VARANNY_FORMS.encode())
    after = bash(f'. {TCI_LIB}\ntci_export_lines < "$1"', {"LC_ALL": "C", "PATH": os.defpath}, file)
    shells_own = ("LC_ALL", "PATH", "PWD", "SHLVL", "_", "OLDPWD")
    assert P.read_settings(file) == {k: v for k, v in after.items() if k not in shells_own}
    assert P.read_settings(file)["VARANNY_CALL"] == '"K1ABC"'


@pytest.mark.parametrize("forms", [VARANNY_FORMS, "", "VARANNY_CALL=\nVARANNY_PORT=\n"
                                   "XARA_HF_BANDWIDTH=\nXARA_DRIVE_DB=\n  VARANNY_CALL=K1ABC\n"])
def test_varanny_run_uses_what_the_station_reads(home, tmp_path, forms):
    paths = opened(home, tmp_path)
    file = paths.settings / "varanny.env"
    file.write_bytes(forms.encode())
    env = {**P.launcher_env(paths, "varanny"), "LC_ALL": "C"}
    script = "\n".join((f". {TCI_LIB}", 'settings="$1"',
                        shell_function("varanny-run.sh", "read_settings"), "read_settings"))
    after = bash(script, env, file)
    station = P.in_effect(paths, "varanny.env")
    for key in P.DEFAULTS["varanny.env"]:
        assert after[key] == env[key] == station[key], key


def test_the_precheck_reads_the_same_values(tmp_path):
    file = tmp_path / "varanny.env"
    file.write_bytes(VARANNY_FORMS.encode())
    setting = next(line for line in (ROOT / "deploy" / "helpers" / "varanny-precheck.sh")
                   .read_text().splitlines() if line.startswith("setting() {"))
    for key, value in P.read_settings(file).items():
        done = subprocess.run(["bash", "-c", f'{setting}\nprintf %s "$(setting "$1" "$2")"',
                               "bash", str(file), key], env={"LC_ALL": "C", "PATH": os.defpath},
                              capture_output=True, check=True)
        assert done.stdout.decode() == value, key


def test_an_empty_value_is_the_default_as_the_launchers_take_it(home, tmp_path):
    paths = opened(home, tmp_path)
    (paths.settings / "tci.env").write_text("TCI_PORT=\nTCI_BIND=\n")
    env = P.launcher_env(paths, "tci")
    assert env["TCI_PORT"] == P.in_effect(paths, "tci.env")["TCI_PORT"] == "40001"
    assert env["TCI_BIND"] == ""


EXISTING = {
    "plain": "KEY=old\n",
    "indented": "  KEY=old\n",
    "tabbed and quoted": '\tKEY="old"\n',
    "with CR": "KEY='old'\r\n",
    "indented after": "KEY=old\n  KEY=older\n",
    "indented before": "  KEY=old\nKEY=older\n",
    "none": "# KEY=comment\n",
}
VALUES = ("new", '"quoted"', "'quoted'", '"', "  spaced  ", "cr\t", "", "a=b # c", "\"'x'\"")


@pytest.mark.parametrize("name", ["tci.env", "varanny.env"])
@pytest.mark.parametrize("form", EXISTING)
def test_what_merge_writes_is_what_is_read_back(tmp_path, name, form):
    file = tmp_path / name
    for value in VALUES:
        file.write_bytes(("# kept\n" + EXISTING[form] + "OTHER=1\n").encode())
        P.merge_settings(file, {"KEY": value})
        assert P.read_settings(file) == {"KEY": value, "OTHER": "1"}, repr(value)
        assert file.read_text().startswith("# kept\n")


def test_merge_takes_no_key_the_reader_would_not_see(tmp_path):
    for name, key in (("varanny.env", "lower"), ("varanny.env", "A B"), ("tci.env", "#A")):
        with pytest.raises(ValueError):
            P.merge_settings(tmp_path / name, {key: "1"})
        assert not (tmp_path / name).exists()
