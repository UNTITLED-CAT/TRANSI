#!/usr/bin/env python3
"""Turns open map data into the street map that the phone draws itself.

Usage: build_streets.py --fetch DATA_DIR      reads the region out of the public Overture release
       build_streets.py DATA_DIR OUT_FILE     writes the map, lib/src/streets.dart reads it

The environment variable REGION names the region, see regions.json. DATA_DIR/closed.json, made by fetch_closed.py, holds the tracks and stops that are closed for works.
Without it the map has gaps there.

Needs pyarrow and shapely 2. The data come from OpenStreetMap through Overture Maps (ODbL).

The file, inside gzip. Numbers are varints; signed ones hold the sign in their lowest bit.
  head    length, JSON: format, attribution and the levels. Each level has the zoom of its tiles,
          the zoom of the map from which it is used, and the areas that it covers as tile rows
          and columns [x0, y0, x1, y1). An empty list stands for the whole area, which is given
          as shares of the world in Web Mercator, as in the names of places. "closed" lists the
          stops that are closed for works.
  names   length, UTF-8 lines. Number 0 is "no name".
  places  count, then for each: kind, name number, people / 100, x, y in units of the last level
  levels  tile count, then for each tile: signed x and y (steps from the last one), how far its
          content reaches over its own area (west, north, east, south, in 1/16 tiles), size in bytes.
          The content of all tiles follows. A tile has UNITS units a side.
  tile    groups: kind + flags, size in bytes, count, then for each shape: a name number if the kind
          has names, the number of points, signed steps of x and y. The first point is a step from
          the first point of the shape before. The rings of an area follow each other, holes turn
          the other way round.
"""
import gzip, itertools, json, math, os, re, sys, time
from collections import defaultdict

import numpy as np
import pyarrow.parquet as pq
import shapely, shapely.ops
from shapely import STRtree

sys.path.append(os.path.dirname(os.path.abspath(__file__)))  # python3 -I leaves this folder out
import region

UNITS = 2048
SIZE = 40075016.7 * math.cos(math.radians(49))  # the width of the world, in metres as they are at 49 degrees north
WIDE, DETAIL, HOUSES = region.AREA, region.DETAIL, region.HOUSES
CITY = DETAIL[0]


def sources(wide, city, houses):
    return {
        "segment": ("transportation", wide, ["geometry", "subtype", "class", "subclass", "names", "road_flags",
                                             "rail_flags"]),
        "water": ("base", wide, ["geometry", "subtype", "class", "names"]),
        "land_use": ("base", wide, ["geometry", "subtype", "class"]),
        "land": ("base", wide, ["geometry", "subtype", "class"]),
        "infrastructure": ("base", city, ["geometry", "subtype", "class"]),
        "division": ("divisions", wide, ["geometry", "subtype", "class", "names", "population"]),
        "building": ("buildings", houses, ["geometry", "height"]),
    }


# The numbers are part of the format, see StreetKind in streets.dart.
BUILT, FOREST, GREEN, WATER, PLAZA, BUILDING, PLATFORM = range(7)
STREAM, RIVER = 8, 9
DRIVE, TRACK, FOOTWAY, SERVICE, WALK, STREET, TERTIARY, SECONDARY, PRIMARY, TRUNK, MOTORWAY, LINK = range(16, 28)
RAIL, RAIL_MORE, RAIL_ALL, TRAM, TRAM_CLOSED = range(32, 37)
BRIDGE, TUNNEL = 64, 128
NAMED = {STREAM, RIVER, *range(DRIVE, LINK + 1)}
CITIES, TOWN, VILLAGE, HAMLET, DISTRICT, QUARTER, SQUARE = range(7)

STREETS = {
    "motorway": MOTORWAY, "trunk": TRUNK, "primary": PRIMARY, "secondary": SECONDARY, "tertiary": TERTIARY,
    "residential": STREET, "living_street": STREET, "unclassified": STREET, "pedestrian": WALK, "service": SERVICE,
    "footway": FOOTWAY, "path": FOOTWAY, "steps": FOOTWAY, "cycleway": FOOTWAY, "bridleway": FOOTWAY, "track": TRACK,
}


# Names of building projects and of halves of districts, that nobody uses to find the way.
NO_QUARTER = r"\bTeil\b|\d|Areal|Center|Living|Upper|Kolleg|YOUNIQ|[Bb]ahnhof|Carr[ée]|[Ss]traße$|^Rathaus$"


def fetch(folder, boxes):
    """Reads only the parts of the files that touch the [boxes] of sources()."""
    import pyarrow as pa, pyarrow.compute as pc, pyarrow.fs as fs

    import overture

    s3 = overture.store()
    release = f"{overture.BUCKET}{overture.release(s3)}/"
    for name, (theme, (w, s, e, n), columns) in boxes.items():
        parts = []
        for f in s3.get_file_info(fs.FileSelector(f"{release}theme={theme}/type={name}/")):
            file = pq.ParquetFile(s3.open_input_file(f.path))
            at = {file.metadata.schema.column(i).path: i for i in range(file.metadata.num_columns)}
            limits = [("xmin", "min", e, 1), ("xmax", "max", w, -1), ("ymin", "min", n, 1), ("ymax", "max", s, -1)]
            hit = [
                g for g in range(file.metadata.num_row_groups)
                if all(
                    getattr(file.metadata.row_group(g).column(at[f"bbox.{k}"]).statistics, m) * sign <= v * sign
                    for k, m, v, sign in limits
                )
            ]
            if hit:
                t = file.read_row_groups(hit, columns=columns + ["bbox"])
                side = lambda k: pc.struct_field(t["bbox"], k)
                keep = pc.and_(pc.less_equal(side("xmin"), e), pc.greater_equal(side("xmax"), w))
                keep = pc.and_(keep, pc.and_(pc.less_equal(side("ymin"), n), pc.greater_equal(side("ymax"), s)))
                parts.append(t.filter(keep).drop_columns(["bbox"]))
        table = pa.concat_tables(parts, promote_options="permissive")
        pq.write_table(table, f"{folder}/{name}.parquet")
        print(name, table.num_rows, flush=True)


def project(c):
    """Degrees to Web Mercator metres, y to the south, the origin in the north west of the world."""
    y = .5 - np.arcsinh(np.tan(np.radians(c[:, 1]))) / (2 * math.pi)
    return np.column_stack([(c[:, 0] / 360 + .5) * SIZE, y * SIZE])


def area(box):
    (x0, y1), (x1, y0) = project(np.array([box[:2], box[2:]], float))
    return shapely.box(x0, y0, x1, y1)


def load(folder, name):
    t = pq.read_table(f"{folder}/{name}.parquet")
    g = shapely.transform(shapely.from_wkb(t["geometry"].to_numpy(zero_copy_only=False)), project)
    return g, t.drop_columns(["geometry"]).to_pylist()


def lines(g):
    parts = shapely.get_parts(np.atleast_1d(g))
    return [p for p in parts if shapely.get_type_id(p) == 1 and p.length > 0]


def polygons(g):
    parts = shapely.get_parts(np.atleast_1d(g))
    while (shapely.get_type_id(parts) > 3).any():
        parts = shapely.get_parts(parts)
    return parts[shapely.get_type_id(parts) == 3]


def flagged(line, *rules):
    """Cuts a line where a flag such as is_bridge begins or ends: [(part, flags)]."""
    rules = [r for rule in rules for r in rule or []]
    always = {v for r in rules if not r["between"] for v in r["values"]}
    some = [r for r in rules if r["between"]]
    if not some:
        return [(line, always)]
    cuts = sorted({0, 1, *(b for r in some for b in r["between"])})
    out = []
    for a, b in zip(cuts, cuts[1:]):
        if (b - a) * line.length < .5:
            continue
        here = {v for r in some if r["between"][0] <= a and b <= r["between"][1] for v in r["values"]}
        out.append((shapely.ops.substring(line, a, b, normalized=True), always | here))
    return out


# What is on the map ------------------------------------------------------------------------


def merged(groups, tolerance):
    """Joins pieces of one street that follow each other: {key: lines} -> [(key, line)]."""
    out = []
    for key, g in groups.items():
        one = shapely.line_merge(shapely.multilinestrings(g)) if len(g) > 1 else g[0]
        out += [(key, p) for p in lines(shapely.simplify(one, tolerance))]
    return out


def size(p):
    """A point that is the same for all the lines that meet in it."""
    return round(p[0], 1), round(p[1], 1)


def steps(g):
    """From point to point along a line, the same in both directions."""
    return [frozenset((size(a), size(b))) for a, b in zip(g.coords, g.coords[1:])]


def strokes(rows):
    """Joins tracks through their switches, always straight on: [(line, worth)] -> the same, but long."""
    ends = {size(p) for g, _ in rows for p in (g.coords[0], g.coords[-1])}
    parts = []
    for g, worth in rows:
        q = list(g.coords)
        cut = [0, *(i for i in range(1, len(q) - 1) if size(q[i]) in ends), len(q) - 1]
        parts += [(q[a:b + 1], worth) for a, b in zip(cut, cut[1:])]
    nodes = defaultdict(list)
    for i, (q, worth) in enumerate(parts):
        for end, (p, inner) in enumerate(((q[0], q[1]), (q[-1], q[-2]))):
            nodes[size(p)].append((i, end, math.atan2(inner[1] - p[1], inner[0] - p[0]), worth))
    next_to = {}
    for here in nodes.values():
        pairs = []
        for k, (i, a, da, wa) in enumerate(here):
            for j, b, db, wb in here[k + 1:]:
                bend = abs(math.pi - abs(da - db) % (2 * math.pi))
                if i != j and bend < .6:
                    pairs.append((bend + .1 * abs(wa - wb), (i, a), (j, b)))
        for _, a, b in sorted(pairs):
            if a not in next_to and b not in next_to:
                next_to[a], next_to[b] = b, a
    out, used = [], set()
    # From the open ends first; what is left then are rings.
    for i, end in sorted(((i, e) for i in range(len(parts)) for e in (0, 1)), key=lambda x: x in next_to):
        if i in used:
            continue
        line, total, weight = [], 0, 0
        while i not in used:
            used.add(i)
            q, worth = parts[i]
            q = q[::-1] if end else q
            line += q[1:] if line else q
            size_here = sum(map(math.dist, q, q[1:]))
            total, weight = total + size_here, weight + size_here * worth
            if (i, 1 - end) not in next_to:
                break
            i, end = next_to[(i, 1 - end)]
        if total > 0:
            out.append((shapely.LineString(line), weight / total))
    return out


def chosen(rows, worth, least):
    """The tracks of trains with passengers and the long ones, each in one piece, and what they
    need to reach the next track: no line starts out of nowhere. Returns them, and the rest."""
    on = defaultdict(set)
    for i, (g, _) in enumerate(rows):
        for p in g.coords:
            on[size(p)].add(i)
    drawn = {i for i, (g, w) in enumerate(rows) if w >= worth or g.length > least}
    todo = list(drawn)
    while todo:
        i = todo.pop()
        for p in (rows[i][0].coords[0], rows[i][0].coords[-1]):
            others = on[size(p)] - {i}
            if others and not others & drawn:
                best = max(others, key=lambda j: (rows[j][1], rows[j][0].length))
                drawn.add(best)
                todo.append(best)
    return [rows[i][0] for i in sorted(drawn)], [r for i, r in enumerate(rows) if i not in drawn]


def thinned(rows, near, least):
    """Of tracks side by side only one stays: the important and long ones first. A track that
    leaves another one is drawn from where it leaves. Returns the lines to draw, and the rest."""
    order = sorted(range(len(rows)), key=lambda i: -rows[i][0].length * (1 + 2 * rows[i][1]))
    tree, kept, left, step = STRtree([g for g, _ in rows]), {}, [], 8
    for i in order:
        g, worth = rows[i]
        beside = [k for j in tree.query(g, predicate="dwithin", distance=near) for k in kept.get(int(j), ())]
        if not beside:
            if g.length > least or worth > 1:
                kept[i] = [g]
            else:
                left.append(rows[i])
            continue
        at = np.append(np.arange(0, g.length, step), g.length)
        far = shapely.distance(shapely.line_interpolate_point(g, at), shapely.multilinestrings(beside))
        spans, n = [], len(at)
        own = np.flatnonzero(np.diff(np.concatenate([[False], far > near, [False]]).astype(int)))
        for a, b in own.reshape(-1, 2).tolist():
            b -= 1
            if at[b] - at[a] < least:
                continue
            for _ in range(60):  # back to the switch, but not all along a second track
                if a and far[a] > 5:
                    a -= 1
                if b < n - 1 and far[b] > 5:
                    b += 1
            if spans and a <= spans[-1][1]:
                spans[-1][1] = b
            else:
                spans.append([a, b])
        if spans:
            kept[i] = [shapely.ops.substring(g, at[a], at[b]) for a, b in spans]
        rest = zip([0, *(at[b] for _, b in spans)], [*(at[a] for a, _ in spans), g.length])
        left += [(shapely.ops.substring(g, a, b), worth) for a, b in rest if b - a > 1]
    return [g for some in kept.values() for g in some], left


def closed(g, gap, tolerance, least, hole=None):
    """Areas grown together over gaps, without crumbs and small holes."""
    g = shapely.simplify(g, tolerance / 3)  # what vanishes later need not be joined first
    g = shapely.union_all(shapely.buffer(shapely.make_valid(g), gap, quad_segs=2))
    g = polygons(shapely.simplify(shapely.buffer(polygons(g), -gap, quad_segs=2), tolerance))
    out = []
    for p in g[shapely.area(g) >= least]:
        rings = [r for r in p.interiors if shapely.Polygon(r).area >= (hole or least)]
        out.append(shapely.Polygon(p.exterior, rings))
    return shapely.make_valid(np.array(out)) if out else np.array([])


# How it is written -------------------------------------------------------------------------


def number(out, n):
    while n > 127:
        out.append(n & 127 | 128)
        n >>= 7
    out.append(n)


def signed(out, n):
    number(out, n << 1 if n >= 0 else (-n << 1) - 1)


class Level:
    """One grade of detail. With [only], a box in tiles, nothing else is kept, and what crosses its
    edge is there on both sides: squares are drawn even when their neighbours are not there."""

    def __init__(self, zoom, start, areas=(), only=None):
        self.zoom, self.start, self.only = zoom, start, only
        self.scale = UNITS * 2 ** zoom / SIZE
        side = SIZE / 2 ** zoom
        self.areas = []
        for a in areas:  # only tiles that the data fill
            x0, y0, x1, y1 = (v / side for v in a.bounds)
            self.areas.append([math.ceil(x0), math.ceil(y0), math.floor(x1), math.floor(y1)])
        self.reach = [shapely.box(*(v * side for v in a)) for a in self.areas or ([only] if only else [])]
        self.tiles = defaultdict(lambda: defaultdict(list))
        self.points = defaultdict(int)

    def _units(self, c):
        q = np.rint(np.asarray(c) * self.scale).astype(np.int64)
        return q[np.concatenate([[True], (q[1:] != q[:-1]).any(axis=1)])].tolist()

    def _seen(self, g):
        g = np.asarray(g)
        if not self.reach or not len(g):
            return g
        return g[np.any([shapely.intersects(g, r) for r in self.reach], axis=0)]

    def _near(self, x0, y0, x1, y1):
        """Whether tiles are needed: those outside of the areas only where their content may reach in."""
        more = 2
        if self.only:
            a, b, c, d = self.only
            return x1 >= a and x0 < c and y1 >= b and y0 < d
        return not self.areas or any(
            x1 >= a - more and x0 < c + more and y1 >= b - more and y0 < d + more for a, b, c, d in self.areas)

    def _home(self, ax, ay, bx, by):
        """The tile of a step along a line. None: it is not kept."""
        x, y = (ax + bx) // 2 // UNITS, (ay + by) // 2 // UNITS
        if self.only:
            x0, y0, x1, y1 = self.only
            if max(ax, bx) < x0 * UNITS or min(ax, bx) > x1 * UNITS or max(ay, by) < y0 * UNITS or min(ay, by) > y1 * UNITS:
                return None
            x, y = min(max(x, x0), x1 - 1), min(max(y, y0), y1 - 1)
        return x, y

    def add_lines(self, kind, rows):
        """rows: (name, line). A long line is cut at points of its own, near the edges of tiles."""
        for name, g in rows:
            if self.reach and not any(g.intersects(r) for r in self.reach):
                continue
            q = self._units(shapely.get_coordinates(g))
            if len(q) < 2:
                continue
            begin, home, pieces = 0, None, []
            for i in range(1, len(q)):
                tile = self._home(*q[i - 1], *q[i])
                if i > 1 and tile != home:
                    pieces.append((home, q[begin:i]))
                    begin = i - 1
                home = tile
            for tile, piece in [*pieces, (home, q[begin:])]:
                if tile and self._near(*tile, *tile):
                    self.tiles[tile][kind].append((name, [piece]))
                    self.points[kind & 63] += len(piece)

    def add_areas(self, kind, g):
        """Large areas are cut into tiles that overlap a little, so that no seam shows."""
        side = UNITS / self.scale
        for p in self._seen(g):
            x0, y0, x1, y1 = p.bounds
            tiles = [math.floor(v / side) for v in (x0, y0, x1, y1)]
            if max(x1 - x0, y1 - y0) < .3 * side:
                x, y = (math.floor(v / 2 / side) for v in (x0 + x1, y0 + y1))
                if self.only:
                    x, y = min(max(x, self.only[0]), self.only[2] - 1), min(max(y, self.only[1]), self.only[3] - 1)
                tiles = [x, y] * 2
            self._cut(kind, p, *tiles)

    def _cut(self, kind, p, x0, y0, x1, y1):
        """Halves an area until each part lies in one tile: much faster than tile by tile."""
        if not self._near(x0, y0, x1, y1):
            return
        if (x0, y0) == (x1, y1):
            return self._area(kind, (x0, y0), p)
        x, y, side, more = (x0 + x1) // 2, (y0 + y1) // 2, UNITS / self.scale, 6 / self.scale
        halves = ((x0, y0, x, y1), (x + 1, y0, x1, y1)) if x1 - x0 > y1 - y0 else ((x0, y0, x1, y), (x0, y + 1, x1, y1))
        for a, b, c, d in halves:
            box = a * side - more, b * side - more, (c + 1) * side + more, (d + 1) * side + more
            for q in polygons(shapely.clip_by_rect(p, *box)):
                self._cut(kind, q, a, b, c, d)

    def _area(self, kind, tile, p):
        p = shapely.orient_polygons(p)
        rings = [self._units(shapely.get_coordinates(r))[:-1] for r in (p.exterior, *p.interiors)]
        rings = [r for r in rings if len(r) > 2]
        if rings:
            self.tiles[tile][kind].append((None, rings))
            self.points[kind] += sum(map(len, rings))

    def write(self, out, names):
        body, last = bytearray(), (0, 0)
        number(out, len(self.tiles))
        for tile in sorted(self.tiles, key=lambda t: (t[1], t[0])):
            ox, oy = tile[0] * UNITS, tile[1] * UNITS
            blob, x0, y0, x1, y1 = bytearray(), 0, 0, UNITS, UNITS
            for kind, rows in sorted(self.tiles[tile].items()):
                g, (fx, fy) = bytearray(), (0, 0)
                rows.sort(key=lambda r: (names.get(r[0], 0), r[1][0][0][1], r[1][0][0][0]))
                number(g, sum(len(rings) for _, rings in rows))
                for name, rings in rows:
                    for ring in rings:
                        if kind & 63 in NAMED:
                            number(g, names.get(name, 0))
                        number(g, len(ring))
                        x, y = fx, fy
                        for i, (px, py) in enumerate(ring):
                            px, py = px - ox, py - oy
                            signed(g, px - x), signed(g, py - y)
                            x, y = px, py
                            if not i:
                                fx, fy = x, y
                            x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
                number(blob, kind), number(blob, len(g))
                blob += g
            signed(out, tile[0] - last[0]), signed(out, tile[1] - last[1])
            last = tile
            for over in (-x0, -y0, x1 - UNITS, y1 - UNITS):
                number(out, -(-over * 16 // UNITS))
            number(out, len(blob))
            body += blob
        out += body


CLOCK = time.time()


def done(what):
    print(f"{time.time() - CLOCK:5.0f} s  {what}", flush=True)


def collect(folder, far, mid, near):
    """Puts the map into the levels. Returns the names of places, and the stops that are closed."""
    detail = shapely.buffer(shapely.union_all(near.reach), 300)

    # Streets and rails.
    geometry, rows = load(folder, "segment")
    inside = shapely.intersects(geometry, detail)
    city, wide, rails = defaultdict(list), defaultdict(list), []
    for g, r, close in zip(geometry, rows, inside):
        kind, small = STREETS.get(r["class"]) if r["subtype"] == "road" else None, r["subclass"]
        if r["subtype"] == "rail":
            for part, flags in flagged(g, r["rail_flags"]):
                if r["class"] in ("unknown", "funicular", "monorail") or flags & {"is_abandoned", "is_disused"}:
                    continue
                local = r["class"] in ("tram", "light_rail")
                worth = 2 * ("is_passenger" in flags) + bool(r["names"])
                rails.append((part, worth, local, TUNNEL if "is_tunnel" in flags else 0, close))
        name = (r["names"] or {}).get("primary")
        if kind == WALK and not name:
            kind = FOOTWAY  # a way over a square, not a street
        if kind is None or small in ("sidewalk", "crosswalk", "cycle_crossing"):
            continue
        if small in ("parking_aisle", "driveway"):
            kind = DRIVE
        main_road = kind in (MOTORWAY, TRUNK, PRIMARY, SECONDARY, TERTIARY)
        if not close and not main_road:
            continue
        for part, flags in flagged(g, r["road_flags"]):
            if flags & {"is_abandoned", "is_under_construction", "is_indoor"}:
                continue
            # Ways inside of stations and car parks lead nobody through the town.
            if flags & {"is_tunnel", "is_covered"} and (kind == FOOTWAY or kind in (SERVICE, DRIVE) and not name):
                continue
            flag = TUNNEL if "is_tunnel" in flags else BRIDGE if "is_bridge" in flags else 0
            k = kind
            if "is_link" in flags or small == "link":
                k = LINK if kind in (MOTORWAY, TRUNK) else TERTIARY
            if close:
                city[(k | flag, name)].append(part)
            if main_road:
                wide[(k, name)].append(part)
    for (kind, name), g in merged(city, .7):
        if kind & 63 == TRACK:
            near.add_lines(kind, [(name, g.simplify(2))])
        elif kind & 63 != FOOTWAY or name or g.length > 26:
            near.add_lines(kind, [(name, g)])
    for (kind, name), g in merged(wide, 5):
        mid.add_lines(kind, [(name, g)])
    for (kind, name), g in merged({k: v for k, v in wide.items() if k[0] in (MOTORWAY, TRUNK, PRIMARY)}, 45):
        if g.length > 300:
            far.add_lines(kind, [(None, g)])
    done("streets")

    plain = lambda g, tolerance: [(None, p) for p in shapely.simplify(np.array(g, object), tolerance)]
    trains = strokes([(g, worth) for g, worth, local, _, _ in rails if not local])
    far.add_lines(RAIL, plain(thinned(trains, 200, 2500)[0], 45))
    mid.add_lines(RAIL, plain(chosen(trains, 1.5, 2500)[0], 3))
    below = {step for g, _, local, f, close in rails if not local and f and close for step in steps(g)}
    left = strokes([(g, w) for g, w, local, _, close in rails if not local and close])
    for kind, worth, least in ((RAIL, 1.5, 2500), (RAIL_MORE, 9, 400), (RAIL_ALL, 0, 0)):
        drawn, left = chosen(left, worth, least)
        # A track is one piece also where it dives into a tunnel, only drawn in another way.
        parts = defaultdict(list)
        for g in drawn:
            for dives, some in itertools.groupby(zip(steps(g), g.coords, g.coords[1:]), lambda x: x[0] in below):
                some = list(some)
                parts[TUNNEL if dives else 0].append(shapely.LineString([some[0][1], *(b for _, _, b in some)]))
        for flag, some in parts.items():
            near.add_lines(kind | flag, plain(some, .5))
    # Trams have two tracks, seldom more. All are drawn: a choice among them would tear the lines.
    path = f"{folder}/closed.json"
    closed_for_works = json.load(open(path)) if os.path.exists(path) else {"tracks": [], "stops": []}
    trams = {TRAM: [g for g, _, local, f, _ in rails if local and not f],
             TRAM | TUNNEL: [g for g, _, local, f, _ in rails if local and f],
             TRAM_CLOSED: [shapely.LineString(project(np.array(t))) for t in closed_for_works["tracks"]]}
    for kind, some in trams.items():
        some = [g for g, _ in strokes([(g, 0) for g in some])]
        mid.add_lines(kind & 63, plain(some, 3))
        near.add_lines(kind, plain(some, .5))
    done("rails")

    # Water.
    geometry, rows = load(folder, "water")
    kinds = np.array([r["class"] or "" for r in rows])
    flat = np.isin(shapely.get_type_id(geometry), (3, 6)) & ~np.isin(
        kinds, ("swimming_pool", "wastewater", "sewage", "shoal", "water_storage"))
    pools = polygons(shapely.make_valid(geometry[flat]))
    size = shapely.area(pools)
    near.add_areas(WATER, polygons(shapely.simplify(pools[size > 150], 1)))
    mid.add_areas(WATER, polygons(shapely.simplify(pools[size > 8000], 6)))
    far.add_areas(WATER, polygons(shapely.simplify(pools[size > 1.2e5], 40)))
    city, wide = defaultdict(list), defaultdict(list)
    for g, r in zip(geometry, rows):
        if shapely.get_type_id(g) != 1 or r["class"] not in ("river", "canal", "stream"):
            continue
        name = (r["names"] or {}).get("primary")
        name = name and name.split(" / ")[-1]
        kind = STREAM if r["class"] == "stream" else RIVER
        city[(kind, name)].append(g)
        if kind == RIVER and name:
            wide[(kind, name)].append(g)
    for (kind, name), g in merged(city, 1):
        near.add_lines(kind, [(name, g)])
    for (kind, name), g in merged(wide, 6):
        mid.add_lines(kind, [(name, g)])
    length = defaultdict(float)
    for (_, name), g in wide.items():
        length[name] = sum(p.length for p in g)
    for (kind, name), g in merged({k: v for k, v in wide.items() if length[k[1]] > 25000}, 45):
        far.add_lines(kind, [(name, g)])
    done("water")

    # Forest, parks, built-up areas, squares.
    land, land_rows = load(folder, "land")
    use, use_rows = load(folder, "land_use")
    solid = lambda g: np.isin(shapely.get_type_id(g), (3, 6))
    pick = lambda g, rows, *names: g[solid(g) & np.array([r["class"] in names for r in rows])]
    trees = pick(land, land_rows, "forest", "wood")
    parks = np.concatenate([
        pick(use, use_rows, "park", "village_green", "cemetery", "grave_yard", "allotments", "recreation_ground",
             "golf_course", "grass", "playground", "pitch", "garden", "dog_park", "zoo", "stadium", "track"),
        pick(land, land_rows, "grass", "grassland", "scrub", "heath"),
    ])
    built = pick(use, use_rows, "residential", "industrial", "commercial", "retail", "works", "garages", "hospital",
                 "university", "school", "college", "education", "railway", "construction", "brownfield")
    far.add_areas(FOREST, closed(trees, 90, 45, 4e5))
    far.add_areas(BUILT, closed(built, 90, 45, 3e5))
    mid.add_areas(FOREST, closed(trees, 18, 9, 2e4))
    mid.add_areas(BUILT, closed(built, 25, 9, 2e4))
    mid.add_areas(GREEN, closed(pick(use, use_rows, "park", "cemetery", "golf_course", "allotments"), 15, 9, 2.5e4))
    here = lambda g: g[shapely.intersects(g, detail)]
    near.add_areas(FOREST, closed(here(trees), 4, 2.5, 800))
    near.add_areas(BUILT, closed(here(built), 14, 3, 3000))
    near.add_areas(GREEN, closed(here(parks), 1.5, 1.6, 400, hole=200))
    near.add_areas(PLAZA, closed(here(pick(use, use_rows, "pedestrian", "plaza")), .5, .8, 150, hole=60))
    done("areas")

    # Buildings that touch become one: fewer points, and a calmer picture.
    geometry, _ = load(folder, "building")
    geometry = polygons(shapely.make_valid(geometry))
    geometry = geometry[shapely.area(geometry) > 18]
    middle = shapely.get_coordinates(shapely.centroid(geometry)) // (SIZE / 2 ** 15)
    blocks = defaultdict(list)
    for g, (x, y) in zip(geometry, middle.tolist()):
        blocks[(x, y)].append(g)
    for g in blocks.values():
        g = shapely.buffer(np.array(g), .35, join_style="mitre", mitre_limit=2)
        g = shapely.buffer(shapely.union_all(g), -.35, join_style="mitre", mitre_limit=2)
        g = polygons(shapely.simplify(g, .7))
        near.add_areas(BUILDING, g[shapely.area(g) > 28])
    done("buildings")

    geometry, rows = load(folder, "infrastructure")
    decks = np.array([r["class"] == "platform" for r in rows])
    decks = geometry[decks & solid(geometry)]
    near.add_areas(PLATFORM, polygons(shapely.simplify(shapely.make_valid(decks), .5)))

    # Names of places. The city has its districts both as such and as former towns: once is enough.
    geometry, rows = load(folder, "division")
    places = []
    for g, r in zip(shapely.get_coordinates(geometry).tolist(), rows):
        name, people = (r["names"] or {}).get("primary"), r["population"] or 0
        kind = {"city": CITIES, "town": TOWN, "village": VILLAGE, "hamlet": HAMLET}.get(r["class"])
        if r["subtype"] == "macrohood":
            kind = DISTRICT
        elif r["subtype"] == "neighborhood" and not re.search(NO_QUARTER, name or ""):
            kind = QUARTER
        elif r["subtype"] == "microhood" and re.search(r"[Pp]latz|[Tt]or$|markt$", name or ""):
            kind = SQUARE
        if name and kind is not None:
            places.append((kind, -people, name, *g))
    kept = defaultdict(list)
    for p in sorted(places):
        if p[0] == SQUARE and not any(shapely.contains_xy(r, *p[3:]) for r in near.reach):
            continue
        around = [q[2] for some in kept.values() for q in some if q[0] == DISTRICT and math.dist(p[3:], q[3:]) < 3000]
        if p[0] == QUARTER and any(name in p[2] for name in around):
            continue
        if all(math.dist(p[3:], q[3:]) > (300 if p[0] == SQUARE else 3000) for q in kept[p[2]]):
            kept[p[2]].append(p)
    places = sorted(p for some in kept.values() for p in some)
    done(f"{len(places)} places")
    return places, closed_for_works["stops"]


def pack(levels, places, stops, bounds):
    """The bytes of a file. [bounds] is what it covers, as shares of the world."""
    texts = {name for level in levels for t in level.tiles.values() for rows in t.values() for name, _ in rows if name}
    texts = sorted(texts | {p[2] for p in places})
    names = {n: i for i, n in enumerate(texts, 1)}
    head = json.dumps({
        "format": 1,
        "attribution": "© OpenStreetMap contributors, Overture Maps Foundation",
        "units": UNITS,
        "area": [round(v, 8) for v in bounds],
        "closed": [{"name": s["city"], "lat": s["lat"], "lon": s["lon"], "note": s["note"]}
                   for s in stops],
        "levels": [{"tiles": v.zoom, "from": v.start, "areas": v.areas} for v in levels],
    }, separators=(",", ":"), ensure_ascii=False).encode()
    out = bytearray()
    for text in (head, "\n".join(texts).encode()):
        number(out, len(text))
        out += text
    number(out, len(places))
    for kind, people, name, x, y in places:
        number(out, kind), number(out, names[name]), number(out, -people // 100)
        number(out, round(x * levels[-1].scale)), number(out, round(y * levels[-1].scale))
    for level in levels:
        level.write(out, names)
    return gzip.compress(bytes(out), 9, mtime=0)


def main(folder, target):
    levels = [Level(8, 0), Level(11, 10.2), Level(15, 12.9, [area(b) for b in DETAIL])]
    places, stops = collect(folder, *levels)
    for v in levels:
        print(f"level {v.zoom}: {len(v.tiles)} tiles, points {dict(sorted(v.points.items()))}")
    packed = pack(levels, places, stops, [v / SIZE for v in area(WIDE).bounds])
    open(target, "wb").write(packed)
    done(f"{len(packed) / 1e6:.2f} MB packed")


if __name__ == "__main__":
    if sys.argv[1] == "--fetch":
        fetch(sys.argv[2], sources(WIDE, CITY, HOUSES))
    else:
        main(sys.argv[1], sys.argv[2])
