"""The Maidenhead grid square of a position."""
import math


def maidenhead(lat, lon):
    """Six characters, such as FN20xs, for a latitude and longitude in
    degrees. Anything that is not a number in range gives ""."""
    for v in (lat, lon):
        if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v):
            return ""
    if not (-90 <= lat <= 90 and -180 <= lon <= 180):
        return ""
    x = min(lon + 180, 360 - 1e-9) / 20
    y = min(lat + 90, 180 - 1e-9) / 10
    out = chr(65 + int(x)) + chr(65 + int(y))
    x, y = (x - int(x)) * 10, (y - int(y)) * 10
    out += str(int(x)) + str(int(y))
    x, y = (x - int(x)) * 24, (y - int(y)) * 24
    return out + chr(97 + min(int(x), 23)) + chr(97 + min(int(y), 23))
