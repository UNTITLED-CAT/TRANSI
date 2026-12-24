"""The region that the other scripts work on: the environment variable REGION names it, regions.json
describes it. A middle and a radius are enough, everything else follows from them. Karlsruhe was
the first and has boxes of its own. REGION can also be a square of the map, as 267-175: a tile of
zoom 9, about 50 km a side, see build_times.py.

Boxes are west, south, east, north, in degrees; only rail_box is south, west, north, east.
"""
import json, math, os, re

ID = os.environ.get("REGION", "karlsruhe")
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "regions.json"), encoding="utf-8") as f:
    ALL = json.load(f)


def tile(x, y, zoom):
    """West, south, east, north of a tile of the map."""
    lon = lambda v: v / 2 ** zoom * 360 - 180
    lat = lambda v: math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * v / 2 ** zoom))))
    return lon(x), lat(y + 1), lon(x + 1), lat(y)


TILE = tuple(map(int, ID.split("-"))) if re.fullmatch(r"\d+-\d+", ID) else None
if TILE:
    _w, _s, _e, _n = _own = tile(*TILE, 9)
    _far = lambda by: [_w - by, _s - by, _e + by, _n + by]
    ALL = {ID: {"name": ID, "center": [(_s + _n) / 2, (_w + _e) / 2], "radius_km": 28, "rail_box": [_s, _w, _n, _e],
                "area": _own, "detail": [_own], "houses": _own, "rail_ways": _far(1), "bus_ways": _far(.2)}}
if ID not in ALL:
    raise SystemExit(f"REGION is {ID}, but regions.json has only {', '.join(ALL)}")
_own = ALL[ID]

NAME, (LAT, LON), RADIUS = _own["name"], _own["center"], _own["radius_km"]
PREFIXES = _own.get("prefixes", [])  # how stops of the city begin; the app leaves that out


def around(times, more=0):
    """A box of so many radii, and [more] degrees, around the middle."""
    up = times * RADIUS / 111.2
    side = up / math.cos(math.radians(LAT))
    return [round(v, 4) for v in (LON - side - more, LAT - up - more, LON + side + more, LAT + up + more)]


def _box(name, times, more=0):
    return tuple(_own.get(name) or around(times, more))


# Trains that serve two stops in this box belong to the region, also when they never reach the city.
RAIL_BOX = tuple(_own.get("rail_box") or [around(2.5)[i] for i in (1, 0, 3, 2)])
# What the street map covers at all, where it has every street, and where it has the houses.
AREA = _box("area", 2.3)
DETAIL = [tuple(b) for b in _own.get("detail") or [around(1.03)]]
HOUSES = _box("houses", .68)
# Where tracks and streets are needed to find the ways of the lines: trains come from far away.
RAIL_WAYS, BUS_WAYS = _box("rail_ways", 2.5, .8), _box("bus_ways", 1.5)
