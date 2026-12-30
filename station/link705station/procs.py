"""Finding a launcher's processes, and signalling only those.

A process is known by its number and its start time together: the system gives
a number out again. A process group is known by its members. Its number is not
given out again while one of them is alive, so one member with the recorded
start time shows that the group is still the recorded one, also when the
process that made it has ended.
"""
import os
import subprocess
import sys
from pathlib import Path
from typing import NamedTuple

PROC = "/proc"
PS = ("/bin/ps", "-axo", "pid=,ppid=,pgid=,lstart=")
# The start times must read the same at another time in another time zone.
PS_ENV = {"PATH": "/usr/bin:/bin", "LC_ALL": "C", "TZ": "UTC0"}
PS_LIMIT = 2                    # seconds


class Proc(NamedTuple):
    pid: int
    ppid: int
    pgid: int
    started: str


def from_ps(text):
    """{pid: Proc} from what PS prints. A line that is none is left out."""
    table = {}
    for line in text.splitlines():
        word = line.split()
        try:
            pid, ppid, pgid = (int(w) for w in word[:3])
        except ValueError:
            continue
        if len(word) > 3:
            table[pid] = Proc(pid, ppid, pgid, " ".join(word[3:]))
    return table


def from_proc(root=PROC):
    """{pid: Proc} from /proc, without the processes that have ended and only
    wait for their parent. A start time counts from the computer's own start,
    so that is named with it."""
    root = Path(root)
    try:
        boot = (root / "sys/kernel/random/boot_id").read_text().strip()
    except OSError:
        boot = ""
    table = {}
    for name in os.listdir(root):
        if not name.isdigit():
            continue
        try:
            stat = (root / name / "stat").read_bytes().decode("utf-8", "replace")
        except OSError:
            continue            # it has ended meanwhile
        # The program's name is in brackets and may hold any character.
        field = stat.rpartition(")")[2].split()
        if len(field) > 19 and field[0] not in ("Z", "X"):
            table[int(name)] = Proc(int(name), int(field[1]), int(field[2]),
                                    f"{boot}:{field[19]}")
    return table


def look(limit=None):
    """{pid: Proc} of now, or None when the processes cannot be listed
    within `limit` (at most 2) seconds."""
    limit = PS_LIMIT if limit is None else min(limit, PS_LIMIT)
    try:
        if sys.platform != "darwin":
            return from_proc() or None
        out = subprocess.run(PS, env=PS_ENV, stdin=subprocess.DEVNULL, capture_output=True,
                             timeout=limit, check=True).stdout
        return from_ps(out.decode("ascii", "replace")) or None
    except (OSError, subprocess.SubprocessError):
        return None


def descendants(table, roots):
    """The numbers in roots that are in table, and all below them."""
    children = {}
    for proc in table.values():
        children.setdefault(proc.ppid, []).append(proc.pid)
    found, todo = set(), [pid for pid in roots if pid in table]
    while todo:
        pid = todo.pop()
        if pid not in found:
            found.add(pid)
            todo += children.get(pid, ())
    return found


class Groups:
    """The process groups of the programs started here, and of all below them.

    look() brings them up to date; as_json() is what is put on record and
    from_json() reads it back.
    """

    def __init__(self):
        self._of = {}           # pgid: (start of its first process, {pid: start})

    def __bool__(self):
        return bool(self._of)

    def __iter__(self):
        return iter(sorted(self._of))

    def as_json(self):
        return [{"pgid": pgid, "started": started,
                 "members": {str(pid): start for pid, start in sorted(members.items())}}
                for pgid, (started, members) in sorted(self._of.items())]

    @classmethod
    def from_json(cls, data):
        """What cannot be read is left out: it is never signalled."""
        groups = cls()
        for entry in data if isinstance(data, list) else ():
            try:
                pgid, started = int(entry["pgid"]), str(entry["started"])
                members = {int(pid): str(start)
                           for pid, start in entry.get("members", {}).items()}
            except (KeyError, TypeError, ValueError, AttributeError):
                continue
            if started:
                members[pgid] = started
            groups._of[pgid] = (started, members)
        return groups

    def _ours(self, pgid, table):
        """Whether the group in table is the recorded one."""
        if pgid <= 1 or pgid == os.getpgrp():
            return False
        started, members = self._of[pgid]
        first = table.get(pgid)
        if started and first and first.started != started:
            return False
        return any(proc.pgid == pgid and members.get(proc.pid) == proc.started
                   for proc in table.values())

    def add(self, pid, table):
        """A program just started here, the first of a group of its own."""
        proc = table[pid]
        if proc.pgid != pid:
            raise ValueError(f"process {pid} leads no group")
        self._of[pid] = (proc.started, {pid: proc.started})

    def adopt(self, pgid, table):
        """All that is left of the group of a child of ours that ended just
        now: also what it started since the last look. Only right after its
        end, when its number cannot have been given out again."""
        left = {p.pid: p.started for p in table.values() if p.pgid == pgid and p.pid != pgid}
        if left and pgid not in table and pgid > 1 and pgid != os.getpgrp():
            started, members = self._of.get(pgid, ("", {}))
            self._of[pgid] = (started, {**members, **left})

    def take(self, others):
        """All groups of others, which has none afterwards."""
        for pgid, (started, members) in others._of.items():
            mine, known = self._of.get(pgid, (started, {}))
            self._of[pgid] = (mine, {**known, **members})
        others._of = {}

    def look(self, table):
        """The groups as they are in table: new ones below ours are added,
        those with nobody left are dropped. True when anything changed."""
        before = self._of
        barred = {0, 1, os.getpgrp()}
        # A known process is ours in whatever group it is now: one that has
        # just made its own is found also when its parent has ended.
        known = {member for _, members in before.values() for member in members.items()}
        ours = {p.pgid for p in table.values() if (p.pid, p.started) in known} - barred
        ours -= {pgid for pgid in ours & set(before) if not self._ours(pgid, table)}
        while True:
            found = descendants(table, [p.pid for p in table.values() if p.pgid in ours])
            groups = {table[pid].pgid for pid in found} - barred
            if groups <= ours:
                break
            ours |= groups
        self._of = {}
        for pgid in ours:
            members = {p.pid: p.started for p in table.values() if p.pgid == pgid}
            started = before[pgid][0] if pgid in before else members.get(pgid, "")
            self._of[pgid] = (started, members)
        return self._of != before

    def signal(self, number, table):
        """The signal to each group that is still the recorded one."""
        for pgid in self:
            if self._ours(pgid, table):
                try:
                    os.killpg(pgid, number)
                except (ProcessLookupError, PermissionError):
                    pass
