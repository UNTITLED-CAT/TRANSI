"""The region that the other scripts work on: the environment variable REGION names it, regions.json
describes it. A middle and a radius are enough, everything else follows from them. Karlsruhe was
the first and has boxes of its own.

Boxes are west, south, east, north, in degrees; only rail_box is south, west, north, east.
"""
import json, math, os

ID = os.environ.get("REGION", "karlsruhe")
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "regions.json"), encoding="utf-8") as f:
    ALL = json.load(f)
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
