"""The PTT method: how the radio is keyed, as arguments to rigctld.

RIG (a CAT command), RTS or DTR (that line of the CAT port) or NONE (VOX, or
keyed by hand). A line that is not the PTT line is held off: opening the port
raises it. Hardware handshake is off, and named first: Hamlib refuses a line
state for a radio whose default it is, and with it on the kernel drives RTS.
The Lab599 radios (Hamlib models 2050 and 2060) are keyed by CAT whatever
method is saved.

`python3 -m link705tci.ptt PTT DEVICE MODEL` prints the arguments, one a
line, for the shell launchers; exit 2 when they are not understood.
"""
import sys

LAB599 = (2050, 2060)
METHODS = ("RIG", "RTS", "DTR", "NONE")
_OFF = "--set-conf=serial_handshake=None,rts_state=OFF,dtr_state=OFF"


def method(ptt, model):
    """The method a radio of this Hamlib model is keyed by, when ptt is saved."""
    if ptt not in METHODS:
        raise ValueError(f"the PTT method must be one of {', '.join(METHODS)}, not {ptt!r}")
    return "RIG" if model in LAB599 else ptt


def rigctld_args(ptt: str, device: str, model: int) -> list[str]:
    ptt = method(ptt, model)
    if ptt == "RTS":
        return ["-p", device, "-P", "RTS", "--set-conf=serial_handshake=None,dtr_state=OFF"]
    if ptt == "DTR":
        return ["-p", device, "-P", "DTR", "--set-conf=serial_handshake=None,rts_state=OFF"]
    if ptt == "NONE":
        return ["-P", "NONE", _OFF]
    return [_OFF]


def main(argv):
    try:
        ptt, device, model = argv
        args = rigctld_args(ptt, device, int(model))
    except ValueError as e:
        print(f"link705tci.ptt PTT DEVICE MODEL: {e}", file=sys.stderr)
        return 2
    print("\n".join(args))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
