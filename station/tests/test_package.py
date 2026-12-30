"""The frame of the station's tests: the imports and the pretend HOME."""
import subprocess


def test_the_three_packages_are_importable():
    import link705station
    import link705tci
    import link705web

    assert link705station.__doc__ and link705tci and link705web


def test_the_pretend_launchers_log_what_they_were_run_with(home, tmp_path):
    subprocess.run([home / "lib" / "tci-precheck"], check=True)
    # A launcher gets a cleaned environment, so it must not need one.
    subprocess.run([home / "lib" / "tci-run", "rx"], check=True, env={})
    assert (tmp_path / "log").read_text() == "tci-precheck\ntci-run rx\n"
