#!/usr/bin/env python3
"""Adds what the timetable source lacks: the drawn way between stops and the line colours.

Usage: build_shapes.py PACK_STOPS_JSON OUT_FILE WAYS_PARQUET SEGMENTS_JSON...

PACK_STOPS_JSON comes from `dart run bin/stops.dart PACK`, WAYS_PARQUET from fetch_ways.py. The
segment files are answers of the Transitous map/trips endpoint for the region. They know the line
colours and draw many ways, but not all, and some across houses. So every way is looked for on the
tracks and streets, and a line of Transitous only helps to choose between two possible ones.
The result is read by lib/src/shapes.dart.
"""
import gzip, json, math, os, re, sys
from collections import defaultdict

import shapely

sys.path.append(os.path.dirname(os.path.abspath(__file__)))  # python3 -I leaves this folder out
import match_tracks as tracks
import region
from match_tracks import KX, KY

AREA = [region.AREA[i] for i in (1, 0, 3, 2)]  # south, west, north, east: only ways that touch it are worth their bytes
WHEELS = ("BUS", "COACH")
GRAIN = 200000  # steps per degree in the file, about half a metre


def decode(s, p=1e5):
    out, i, la, lo = [], 0, 0, 0
    while i < len(s):
        for k in range(2):
            shift = r = 0
            while True:
                b = ord(s[i]) - 63
                i += 1
                r |= (b & 31) << shift
                shift += 5
                if b < 32:
                    break
            d = ~(r >> 1) if r & 1 else r >> 1
            if k == 0:
                la += d
            else:
                lo += d
        out.append((la / p, lo / p))
    return out


def metres(a, b):
    return math.hypot((a[0] - b[0]) * KY, (a[1] - b[1]) * KX)


def signed(out, n):
    n = n << 1 if n >= 0 else (-n << 1) - 1
    while n > 127:
        out.append(n & 127 | 128)
        n >>= 7
    out.append(n)


def most(votes):
    """The colour with most votes for each line, and how many those were."""
    return {n: max(c.items(), key=lambda x: (x[1], x[0])) for n, c in sorted(votes.items()) if n}


def drawn(files, pack):
    """Lines of Transitous near their first stop, and the colours of the lines of the timetable: by
    name, and by name and operator, because two cities can have an S1 each."""
    grid, seen, colours = defaultdict(list), set(), defaultdict(lambda: defaultdict(int))
    own, serves = defaultdict(lambda: defaultdict(int)), defaultdict(set)
    for (_, _, line), (name, operator) in zip(pack["patterns"], pack["lines"]):
        for s in line:
            y, x = pack["stops"][s]
            serves[(round(y / .002), round(x / .003), name)].add(operator)
    for f in files:
        d = json.load(open(f))
        if not isinstance(d, list):
            continue
        for t in d:
            name = re.sub(r"\s*\(.*", "", t["trips"][0].get("displayName") or "").strip()
            c = (t.get("routeColor") or "").lower()
            if re.fullmatch("[0-9a-f]{6}", c) and c not in ("000000", "ffffff"):
                name = name.replace(" ", "")
                colours[name][c] += 1
                y, x = round(t["from"]["lat"] / .002), round(t["from"]["lon"] / .003)
                for operator in set().union(*(serves.get((y + i, x + j, name), ()) for i in (-1, 0, 1) for j in (-1, 0, 1))):
                    own[(name, operator)][c] += 1
            a, b = (t["from"]["lat"], t["from"]["lon"]), (t["to"]["lat"], t["to"]["lon"])
            wheels = t["mode"] in WHEELS
            key = (*(round(v, 5) for v in (*a, *b)), wheels)
            if key in seen or not (wheels or "RAIL" in t["mode"] or t["mode"] in ("TRAM", "SUBURBAN", "LONG_DISTANCE")):
                continue
            seen.add(key)
            line = decode(t["polyline"])
            if len(line) >= 2:
                grid[(round(a[0] / .002), round(a[1] / .003), wheels)].append((a, b, line, 0))
                # The way back is a fair guess where no trip was seen in that direction.
                grid[(round(b[0] / .002), round(b[1] / .003), wheels)].append((b, a, line[::-1], 25))
    return grid, {n: c for n, (c, _) in most(colours).items()}, [[*n, *c] for n, c in most(own).items()]


def nearest(grid, pa, pb, wheels):
    """The line of Transitous that belongs to a stretch of the timetable, if there is one."""
    gy, gx, best = round(pa[0] / .002), round(pa[1] / .003), None
    straight = metres(pa, pb)
    limit = min(60 if wheels else 200, max(60, straight / 4))
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            for wa, wb, line, guess in grid.get((gy + dy, gx + dx, wheels), ()):
                off = max(metres(pa, wa), metres(pb, wb)) + guess
                size = sum(metres(p, q) for p, q in zip(line, line[1:]))
                # Much longer ways are detours drawn by mistake.
                if off <= limit and size <= 2.5 * straight + 400 and (not best or off < best[0]):
                    best = (off, line)
    return best and best[1]


def ways(pack, file, grid):
    """Every way that was found on tracks and streets: pair of stops to its points in metres."""
    stops, spots = pack["stops"], tracks.flat(pack["stops"])
    area = shapely.box(*tracks.flat([AREA[:2]])[0], *tracks.flat([AREA[2:]])[0])
    found = {}

    def wanted(line):
        """The parts of a line that touch the area."""
        part = []
        for a, b in zip(line, line[1:]):
            if a != b and shapely.LineString(spots[[a, b]]).intersects(area):
                part = part or [a]
                part.append(b)
            elif part:
                yield part
                part = []
        if part:
            yield part

    def search(net, rows, wheels):
        rows = [(trips, part) for trips, line in rows for part in wanted(line)]
        guides = {}
        for pair in {p for _, line in rows for p in zip(line, line[1:])}:
            line = nearest(grid, *(stops[s] for s in pair), wheels)
            line = line and shapely.LineString(tracks.flat(line))
            if line and line.length > .8 * math.dist(*spots[list(pair)]) and net.carries(line):
                guides[pair] = line
        for pair, (votes, line) in tracks.match(net, stops, rows, guides).items():
            if votes > found.get(pair, (0, None))[0]:
                found[pair] = votes, line

    buses = [(trips, line) for mode, trips, line in pack["patterns"] if mode == "bus"]
    rail = [(mode, trips, line) for mode, trips, line in pack["patterns"] if mode != "bus"]
    city, trains = tracks.rails(file, tracks.STREET), tracks.rails(file)
    # Lines with several stops beside tram tracks may use these, all others must not cut through the city.
    street = city.off(spots) + 10 < trains.off(spots)
    under = [(trips, line) for mode, trips, line in rail if mode == "subway"]
    if under:
        # What is called a subway can come up to the street, as in Frankfurt.
        search(tracks.rails(file, (*tracks.STREET, "subway")), under, False)
        rail = [r for r in rail if r[0] != "subway"]
    mixed = [mode == "tram" or street[line].sum() >= min(5, len(line)) for mode, _, line in rail]
    search(city, [r[1:] for r, m in zip(rail, mixed) if m], False)
    search(trains, [r[1:] for r, m in zip(rail, mixed) if not m], False)
    # In a few small towns trains end on tram tracks.
    search(city, [(trips, p) for _, trips, line in rail for p in zip(line, line[1:]) if p not in found], False)
    # Where a tram has no track at all, a bus runs in its place.
    buses += [(trips, p) for mode, trips, line in pack["patterns"] if mode in ("tram", "subway")
              for p in zip(line, line[1:]) if p not in found]
    search(tracks.streets(file), buses, True)
    # Two stops at one spot of the track have no way between them.
    return {pair: line for pair, (_, line) in found.items() if len(line) > 1}


def write(path, stops, found, names, own):
    out = bytearray()
    head = json.dumps({"format": 2, "grain": GRAIN, "colours": names, "own": own}, separators=(",", ":")).encode()
    signed(out, len(head))
    out += head
    signed(out, len(found))
    last = 0
    for (a, b), line in sorted(found.items()):
        far = tracks.length(line)
        line = shapely.get_coordinates(shapely.simplify(shapely.LineString(line), 1 if far < 5000 else 3))
        signed(out, a - last), signed(out, b - a), signed(out, len(line))
        last, (y, x) = a, (round(v * GRAIN) for v in stops[a])
        for px, py in line:
            ny, nx = round(py / KY * GRAIN), round(px / KX * GRAIN)
            signed(out, ny - y), signed(out, nx - x)
            y, x = ny, nx
    packed = gzip.compress(bytes(out), 9, mtime=0)
    with open(path, "wb") as f:
        f.write(packed)
    print(len(found), "ways", len(names), "colours", f"{len(packed)/1e6:.2f} MB")


def main():
    pack = json.load(open(sys.argv[1]))
    grid, names, own = drawn(sys.argv[4:], pack)
    found = ways(pack, sys.argv[3], grid)
    write(sys.argv[2], pack["stops"], found, names, own)
    kinds = defaultdict(set)
    for mode, _, line in pack["patterns"]:
        kinds[mode].update(zip(line, line[1:]))
    print({k: f"{sum(p in found for p in v)} of {len(v)}" for k, v in kinds.items()})


if __name__ == "__main__":
    main()
