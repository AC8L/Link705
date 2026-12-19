"""What the two CAT back ends share: their errors and the state they report.

A back end has `modes` (TCI's names of the modes it selects), status(),
set_frequency(hz), set_mode(name), key() and unkey().
"""
from dataclasses import dataclass


class CatError(Exception):
    """The radio did not answer, refused a command or answered something else."""


class ModeBlocked(CatError):
    """A command that would select CW or CW-R, or a mode this radio is not driven in."""


@dataclass
class Status:
    freq: int
    tx: bool
    mode: str
