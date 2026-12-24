#!/usr/bin/env python3
"""Builds the street map in squares, which the app fetches one by one while somebody looks at the map.

Usage: build_squares.py --list                 the squares that squares.json asks for, as JSON
       build_squares.py X-Y WORK_DIR OUT_DIR   builds one of them
       build_squares.py --index OUT_DIR        joins what was built to map.json and one file of the far view

A square is a tile of zoom 9, about 50 km a side. Its file holds parts that follow each other, and the
app reads one part by its place in the file. Each part is a small street map as build_streets.py
describes it, packed for itself:
  mid     16 tiles of zoom 11, for the map from zoom 10.2 on
  near    64 parts, row by row, each with 64 tiles of zoom 15: every street and house
The far view of all squares together is a file of its own, packed in the same way.

map.json   format, and for each square: name, size of the file, sizes of the 65 parts. 0 is an empty part.
"""
import glob, hashlib, json, math, os, shutil, sys

import shapely

sys.path.append(os.path.dirname(os.path.abspath(__file__)))  # python3 -I leaves this folder out
import build_streets as streets
import fetch_closed
from build_streets import CITIES, HAMLET, QUARTER, SIZE, SQUARE, TOWN, VILLAGE, DISTRICT, Level, area, pack

HERE = os.path.dirname(os.path.abspath(__file__))
FORMAT, ZOOM, MORE = 1, 9, .06  # MORE: degrees around a square, so that its edge fits its neighbour's


def lat(y, zoom):
    return math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * y / 2 ** zoom))))


def box(x, y):
    """West, south, east, north."""
    lon = lambda v: v / 2 ** ZOOM * 360 - 180
    return lon(x), lat(y + 1, ZOOM), lon(x + 1), lat(y, ZOOM)


def wanted():
    with open(os.path.join(HERE, "squares.json"), encoding="utf-8") as f:
        shapes = [shapely.Polygon(p) for p in json.load(f).values()]
    out = set()
    for p in shapes:
        w, s, e, n = p.bounds
        side = 360 / 2 ** ZOOM
        for x in range(int((w + 180) // side), int((e + 180) // side) + 1):
            for y in range(2 ** ZOOM):
                b = box(x, y)
                if b[3] > s and b[1] < n and p.intersects(shapely.box(*b)):
                    out.add((x, y))
    return sorted(out)


def part(level, x, y, zoom, places, stops):
    """The tiles of [level] in one tile of a smaller zoom, as a file. Empty when nothing is there."""
    k = 2 ** (level.zoom - zoom)
    own = Level(level.zoom, level.start)
    own.areas = [[x * k, y * k, (x + 1) * k, (y + 1) * k]]
    own.tiles = {t: v for t, v in level.tiles.items() if t[0] // k == x and t[1] // k == y}
    if not own.tiles:
        return b""
    side = SIZE / 2 ** zoom
    inside = lambda px, py: px // side == x and py // side == y
    here = [p for p in places if inside(*p[3:])]
    stops = [s for s in stops if inside(*streets.project(streets.np.array([[s["lon"], s["lat"]]], float))[0])]
    return pack([own], here, stops, [v / 2 ** zoom for v in (x, y, x + 1, y + 1)])


def build(x, y, work, out):
    w, s, e, n = box(x, y)
    wide = w - MORE, s - MORE, e + MORE, n + MORE
    data = os.path.join(work, f"{x}-{y}")
    if not os.path.exists(f"{data}/done"):
        shutil.rmtree(data, ignore_errors=True)
        os.makedirs(data)
        streets.fetch(data, streets.sources(wide, wide, wide))
        fetch_closed.main(f"{data}/segment.parquet", f"{data}/closed.json", (w, s, e, n))
        open(f"{data}/done", "w").close()
    streets.done("fetched")

    def level(zoom, start):
        k = 2 ** (zoom - ZOOM)
        return Level(zoom, start, only=[x * k, y * k, (x + 1) * k, (y + 1) * k])
    far, mid, near = level(9, 0), level(11, 10.2), level(15, 12.9)
    places, stops = streets.collect(data, far, mid, near)
    kinds = lambda *k: [p for p in places if p[0] in k]
    parts = [part(mid, x, y, ZOOM, kinds(CITIES, TOWN, VILLAGE, HAMLET, DISTRICT), [])]
    small = kinds(QUARTER, SQUARE)
    parts += [part(near, x * 8 + i, y * 8 + j, ZOOM + 3, small, stops) for j in range(8) for i in range(8)]
    body = b"".join(parts)
    os.makedirs(out, exist_ok=True)
    name = f"{x}-{y}-{hashlib.sha256(body).hexdigest()[:12]}.map"
    with open(os.path.join(out, name), "wb") as f:
        f.write(body)
    with open(os.path.join(out, f"{x}-{y}.far"), "wb") as f:
        f.write(part(far, x, y, ZOOM, kinds(CITIES, TOWN), []))
    with open(os.path.join(out, f"{x}-{y}.json"), "w") as f:
        json.dump({"name": name, "size": len(body), "parts": [len(p) for p in parts]}, f)
    sizes = sorted(map(len, parts[1:]))
    streets.done(f"{x}-{y}: {len(body) / 1e6:.1f} MB, mid {len(parts[0]) / 1e3:.0f} KB, "
                 f"near {sizes[32] / 1e3:.0f} KB in the middle, {sizes[-1] / 1e3:.0f} KB at most")


def index(out):
    squares, far, sizes = {}, bytearray(), []
    for path in sorted(glob.glob(f"{out}/[0-9]*-[0-9]*.json")):
        at = os.path.basename(path)[:-5]
        with open(path) as f:
            squares[at] = json.load(f)
        with open(f"{out}/{at}.far", "rb") as f:
            body = f.read()
        far += body
        sizes.append(len(body))
    name = f"far-{hashlib.sha256(far).hexdigest()[:12]}.map"
    with open(os.path.join(out, name), "wb") as f:
        f.write(far)
    with open(os.path.join(out, "map.json"), "w") as f:
        json.dump({"format": FORMAT, "far": {"name": name, "size": len(far), "parts": sizes}, "squares": squares}, f,
                  separators=(",", ":"))
    print(len(squares), "squares,", f"{sum(s['size'] for s in squares.values()) / 1e6:.0f} MB, far {len(far) / 1e6:.2f} MB")


if __name__ == "__main__":
    if sys.argv[1] == "--list":
        print(json.dumps([f"{x}-{y}" for x, y in wanted()]))
    elif sys.argv[1] == "--index":
        index(sys.argv[2])
    else:
        build(*map(int, sys.argv[1].split("-")), *sys.argv[2:4])
