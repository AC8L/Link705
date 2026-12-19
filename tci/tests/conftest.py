"""Puts tci/ on the path so that the tests import link705tci as the card does."""
import sys
from pathlib import Path

TCI = Path(__file__).resolve().parents[1]
if str(TCI) not in sys.path:
    sys.path.insert(0, str(TCI))
