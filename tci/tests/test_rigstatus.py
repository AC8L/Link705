"""link705tci.rigstatus: the file that says whether the radio answers."""
import logging
import os
import threading

import pytest

from link705tci.rigstatus import RigStatus

log = logging.getLogger("test-rigstatus")


@pytest.fixture
def path(tmp_path):
    return tmp_path / "rig-status"


@pytest.fixture
def renames(monkeypatch):
    """Every rename made: where to, and what the file renamed held."""
    made = []
    replace = os.replace

    def noted(src, dst):
        with open(src) as f:
            made.append((str(dst), f.read(), os.path.dirname(src)))
        replace(src, dst)
    monkeypatch.setattr(os, "replace", noted)
    return made


def test_the_file_holds_one_word_and_a_newline(path):
    s = RigStatus(str(path), log)
    assert not path.exists()                    # nothing is said before the first outcome
    s.note(True)
    assert path.read_bytes() == b"connected\n"
    s.note(False)
    assert path.read_bytes() == b"disconnected\n"


def test_it_is_written_only_on_a_change_and_whole(path, renames):
    s = RigStatus(str(path), log)
    for answers in (True, True, False, False, False, True):
        s.note(answers)
    assert [text for _, text, _ in renames] == ["connected\n", "disconnected\n", "connected\n"]
    assert {(to, folder) for to, _, folder in renames} == {(str(path), str(path.parent))}
    assert os.listdir(path.parent) == ["rig-status"]        # no temporary file is left


def test_a_file_that_is_not_there_any_more_is_written_again(path):
    s = RigStatus(str(path), log)
    s.note(True)
    path.unlink()
    s.note(True)
    assert path.read_text() == "connected\n"


def test_a_word_left_by_another_run_is_replaced(path):
    path.write_text("connected\n")
    RigStatus(str(path), log).note(False)
    assert path.read_text() == "disconnected\n"


@pytest.mark.parametrize("nowhere", ["", None])
def test_with_no_path_nothing_is_written(nowhere, tmp_path, monkeypatch, caplog):
    monkeypatch.chdir(tmp_path)
    s = RigStatus(nowhere, log)
    s.note(True)
    s.note(False)
    assert os.listdir(tmp_path) == [] and caplog.records == []


def test_a_folder_that_is_not_there_is_said_once_and_is_not_fatal(tmp_path, caplog):
    path = tmp_path / "run" / "rig-status"
    s = RigStatus(str(path), log)
    for answers in (True, False, True):
        s.note(answers)
    assert len(caplog.records) == 1 and str(path) in caplog.records[0].getMessage()
    path.parent.mkdir()
    s.note(True)                                # tried again, the word being the same
    assert path.read_text() == "connected\n"


def test_a_rename_that_fails_leaves_no_temporary_file(path, monkeypatch, caplog):
    def refused(src, dst):
        raise PermissionError("no")
    monkeypatch.setattr(os, "replace", refused)
    RigStatus(str(path), log).note(True)
    assert os.listdir(path.parent) == [] and len(caplog.records) == 1


def test_notes_from_several_threads_leave_a_whole_word(path, caplog):
    s = RigStatus(str(path), log)

    def many(answers):
        for _ in range(100):
            s.note(answers)
    threads = [threading.Thread(target=many, args=(i % 2 == 0,)) for i in range(4)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert path.read_text() in ("connected\n", "disconnected\n") and caplog.records == []
    s.note(True)
    assert path.read_text() == "connected\n"
