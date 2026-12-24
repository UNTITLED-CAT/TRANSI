"""Finds the way of vehicles between stops on the tracks and streets of server/fetch_ways.py.

A stop is not on the track but beside it, and several tracks may be near. So whole lines are
matched, not single stretches: a vehicle leaves a stop on the track on which it arrived.
"""
import math
from collections import Counter, defaultdict

import numpy as np
import pyarrow.parquet as pq
import shapely
from scipy.sparse import csr_matrix
from scipy.sparse.csgraph import connected_components, dijkstra
from scipy.spatial import KDTree

import region

KY, KX = 111000, math.cos(math.radians(round(region.LAT))) * 111320  # metres per degree
MAIN = ("motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential")
STREETS = {**dict.fromkeys(MAIN, 1), "living_street": 1.3, "service": 1.5, "unknown": 1.5, "pedestrian": 2, "track": 4}
GONE = {"is_abandoned", "is_disused", "is_under_construction"}
OFF = 10  # cost in metres of every metre between a stop and the track
ELSEWHERE = 500  # cost in metres of leaving a stop on another track than the one of the arrival
AWAY = 450  # a stop may have been put so far from its track, for instance at the station below the bridge of a tram
GATE = 60  # tracks can be missing where they pass through a house or a city gate


def flat(points):
    """Degrees (lat, lon) to metres (x, y)."""
    p = np.asarray(points, float).reshape(-1, 2)
    return np.column_stack((p[:, 1] * KX, p[:, 0] * KY))


def length(line):
    return float(np.hypot(*np.diff(line, axis=0).T).sum())


class Ways:
    """A net of tracks or streets. Every edge can be used in one or both directions: arc 2 * e
    runs along the drawn line, arc 2 * e + 1 against it."""

    def __init__(self, lines, factor, forward, back, bend, reach, spare):
        # Lines touch where they share a point, so they are cut at every shared point.
        owner = np.repeat(np.arange(len(lines)), [len(l) for l in lines])
        points = np.concatenate(lines)
        keys = np.round(points / .02).astype(np.int64)
        _, node, uses = np.unique(keys, axis=0, return_inverse=True, return_counts=True)
        node = node.ravel()
        starts = np.flatnonzero(np.diff(owner, prepend=-1))
        cut = uses[node] > 1
        cut[starts] = cut[np.append(starts[1:], len(points)) - 1] = True
        at = np.flatnonzero(cut)
        self.edges, tails, heads, of = [], [], [], []
        for i, j in zip(at, at[1:]):
            if owner[i] == owner[j]:
                self.edges.append(points[i:j + 1])
                tails.append(node[i]), heads.append(node[j]), of.append(owner[i])
        of = np.array(of)
        self.size = np.array([length(e) for e in self.edges]) + .01
        self.bend, self.reach, self.spare = bend, reach, spare
        n = len(self.edges)
        self.cost = np.empty(2 * n)
        self.cost[0::2] = self.size * factor[of]
        self.cost[1::2] = self.size * factor[of]
        self.open = np.empty(2 * n, bool)
        self.open[0::2], self.open[1::2] = forward[of], back[of]
        self.tail, self.head = np.empty(2 * n, int), np.empty(2 * n, int)
        self.tail[0::2] = self.head[1::2] = tails
        self.head[0::2] = self.tail[1::2] = heads
        self.joins = np.bincount(np.concatenate((tails, heads)))  # how many edges meet at a node
        self.shapes = np.array([shapely.LineString(e) for e in self.edges])
        self.tree = shapely.STRtree(self.shapes)

    def keep_right(self, near=2.5, far=6.5, wrong=.25):
        """On double track, trains and trams of Germany use the right one."""
        of = np.repeat(np.arange(len(self.edges)), np.ceil(self.size / 25).astype(int))
        first = np.flatnonzero(np.diff(of, prepend=-1))
        at = (np.arange(len(of)) - first[of] + .5) / np.bincount(of)[of] * self.size[of]
        here, ahead = (shapely.get_coordinates(shapely.line_interpolate_point(self.shapes[of], at + k)) for k in (-1, 1))
        way = ahead - here
        way /= np.maximum(np.hypot(*way.T), 1e-9)[:, None]
        beside = []
        for side in (1, -1):
            across = side * np.column_stack((way[:, 1], -way[:, 0]))
            probe = shapely.linestrings(np.stack([(here + ahead) / 2 + k * across for k in (near, far)], 1))
            hit = np.zeros(len(of), bool)
            hit[self.tree.query(probe, predicate="intersects")[0]] = True
            beside.append(hit)
        right, left = beside
        for back, bad in enumerate((right & ~left, left & ~right)):
            self.cost[back::2] *= 1 + wrong * np.bincount(of, bad) / np.bincount(of)

    def link(self):
        """Which arc may follow which. A sharp turn costs more, the way straight back is closed."""
        def heading(line, back):
            a = line[-1 if back else 0]
            for b in line[-2::-1] if back else line[1:]:
                if math.hypot(*(b - a)) > 6:
                    break
            return math.atan2(b[1] - a[1], b[0] - a[0])

        out = np.array([heading(e, back) for e in self.edges for back in (False, True)])  # leaving the tail
        into = out.reshape(-1, 2)[:, ::-1].ravel() + math.pi  # reaching the head
        leaving = defaultdict(list)
        for a in np.flatnonzero(self.open):
            leaving[self.tail[a]].append(a)
        rows, cols, costs = [], [], []
        for a in np.flatnonzero(self.open):
            for b in leaving[self.head[a]]:
                turn = abs((math.degrees(out[b] - into[a]) + 180) % 360 - 180)
                if b != a ^ 1 and turn <= self.bend:
                    rows.append(a), cols.append(b), costs.append(self.cost[b] + self.spare * (turn / 90) ** 2)
        self.net = csr_matrix((costs, (rows, cols)), shape=(len(self.cost),) * 2)
        self.part_of = connected_components(self.net, connection="weak")[1]

    def off(self, spots):
        p = shapely.points(spots) if isinstance(spots, np.ndarray) else spots
        return shapely.distance(p, self.shapes[self.tree.nearest(p)])

    def beside(self, spot, wide=False):
        """Places on the net near a stop: (arc, share of it, cost)."""
        p = shapely.Point(*spot)
        least, price, choice = float(self.off(p)), OFF, 12
        if least > 8 * self.reach:
            return []
        radius = least + (3 if wide else 1) * self.reach
        if least > self.reach:  # the stop itself is drawn in a wrong place, so the nearest track means little
            radius, price = max(radius, 2.5 * least), OFF * self.reach / least
        if radius > least + self.reach:
            choice = 40
        near = self.tree.query(p, predicate="dwithin", distance=radius)
        off = shapely.distance(self.shapes[near], p)
        at = np.clip(shapely.line_locate_point(self.shapes[near], p) / shapely.length(self.shapes[near]), 0, 1)
        out, reached = [], set()
        for i in np.argsort(off, kind="stable")[:choice]:
            e, s = near[i], at[i]
            # A line that only goes on from the place found on its neighbour adds nothing.
            end = self.tail[2 * e] if s < 1e-6 else self.head[2 * e] if s > 1 - 1e-6 else None
            if end not in reached or self.joins[end] > 2:
                reached |= {self.tail[2 * e], self.head[2 * e]}
                out += [(a, t, price * off[i]) for a, t in ((2 * e, s), (2 * e + 1, 1 - s)) if self.open[a]]
        return out

    def away(self, spot, others):
        """The same for a stop that is far from its track: only places that are joined with one of [others]."""
        p = shapely.Point(*spot)
        near = self.tree.query(p, predicate="dwithin", distance=AWAY)
        near = near[np.isin(self.part_of[2 * near], self.part_of[[a for a, _, _ in others]])]
        off = shapely.distance(self.shapes[near], p)
        out = []
        for i in np.argsort(off, kind="stable")[:12]:
            e = near[i]
            s = shapely.line_locate_point(self.shapes[e], p, normalized=True)
            # Both ways past the stop have to end at one spot, so only the nearest places will do.
            out += [(a, t, OFF * (off[i] - off.min())) for a, t in ((2 * e, s), (2 * e + 1, 1 - s)) if self.open[a]]
        return out

    def lean(self, guide):
        """The net and its costs with a discount for the ways along a line that is already drawn there."""
        if guide is None:
            return self.net, self.cost
        near = self.tree.query(guide, predicate="dwithin", distance=20)
        at = shapely.line_interpolate_point(self.shapes[near][:, None], [.1, .3, .5, .7, .9], normalized=True)
        near = near[(shapely.distance(at, guide) < 20).all(1)]
        cost = self.cost * 2
        cost[2 * near] /= 2
        cost[2 * near + 1] /= 2
        net = self.net
        return csr_matrix((net.data + (cost - self.cost)[net.indices], net.indices, net.indptr), net.shape), cost

    def carries(self, line):
        """Whether a drawn line runs on this net and not across the country."""
        at = shapely.line_interpolate_point(line, np.arange(5, line.length, 10))
        hit = np.unique(self.tree.query(at, predicate="dwithin", distance=12)[0])
        return len(hit) > .95 * len(at)

    def part(self, arc, a, b):
        """The points of an arc between two shares of it."""
        line = self.edges[arc // 2]
        line = line[::-1] if arc & 1 else line
        if a <= 0 and b >= 1:
            return line
        at = np.concatenate(([0], np.cumsum(np.hypot(*np.diff(line, axis=0).T))))
        lo, hi = a * at[-1], b * at[-1]
        ends = [[np.interp(d, at, line[:, k]) for k in (0, 1)] for d in (lo, hi)]
        return np.array([ends[0], *line[(at > lo) & (at < hi)], ends[1]])


def gates(lines):
    """Straight pieces for tracks that end and go on in the same direction a little farther."""
    ends = np.array([line[k] for line in lines for k in (0, -1)])
    inner = np.array([line[k] for line in lines for k in (1, -2)])
    _, node, uses = np.unique(np.round(np.concatenate(lines) / .02).astype(np.int64), axis=0,
                              return_inverse=True, return_counts=True)
    last = np.cumsum([len(line) for line in lines]) - 1
    first = np.append(0, last[:-1] + 1)
    loose = np.flatnonzero(uses[node.ravel()[np.column_stack((first, last)).ravel()]] == 1)
    ahead = ends[loose] - inner[loose]
    ahead /= np.maximum(np.hypot(*ahead.T), 1e-9)[:, None]
    best = {}
    for i, j in KDTree(ends[loose]).query_pairs(GATE):
        gap = ends[loose[j]] - ends[loose[i]]
        far = math.hypot(*gap)
        if far > .05 and min(ahead[i] @ gap, -(ahead[j] @ gap)) > .85 * far and loose[i] // 2 != loose[j] // 2:
            for a, b in ((i, j), (j, i)):
                best[a] = min(best.get(a, (math.inf, 0)), (far, b))
    return [np.array([ends[loose[a]], ends[loose[b]]]) for a, (_, b) in best.items() if a < b and best[b][1] == a]


TRAINS = "standard_gauge", "narrow_gauge"
STREET = "light_rail", "tram"


def rails(file, local=()):
    """The tracks of trains, with those of the [local] kinds. S-Bahn lines of Karlsruhe use both."""
    t = pq.read_table(file, columns=["geometry", "class", "rail_flags"], filters=[("subtype", "=", "rail")])
    lines, factor = [], []
    flags = [{v for f in row or () for v in f["values"]} for row in t["rail_flags"].to_pylist()]
    for wkb, kind, flag in zip(t["geometry"].to_pylist(), t["class"].to_pylist(), flags):
        if kind in TRAINS + local and not flag & GONE:
            lines.append(flat(shapely.get_coordinates(shapely.from_wkb(wkb))[:, ::-1]))
            factor.append(1 if "is_passenger" in flag else 1.6 if "is_freight" in flag else 1.15)
    if local and lines:
        more = gates(lines)
        lines += more
        factor += [2] * len(more)
    both = np.ones(len(lines), bool)
    ways = Ways(lines, np.array(factor), both, both, bend=60, reach=40, spare=30)
    ways.keep_right()
    ways.link()
    return ways


def streets(file):
    """The streets for buses."""
    t = pq.read_table(file, columns=["geometry", "class", "access_restrictions", "road_flags"], filters=[("subtype", "=", "road")])
    shapes = shapely.from_wkb(t["geometry"].to_numpy(zero_copy_only=False))
    lines, factor, forward, back = [], [], [], []
    for shape, kind, rules, flags in zip(shapes, *(t[c].to_pylist() for c in t.column_names[1:])):
        if any(GONE & set(f["values"]) for f in flags or ()):
            continue
        ways, bus = [True, True], False
        price = STREETS[kind]
        for r in rules or ():
            when = r["when"] or {}
            users, way = when.get("mode"), when.get("heading")
            if when.get("during") or when.get("vehicle") or users and not {"bus", "vehicle", "motor_vehicle"} & set(users):
                continue
            to = [way != "backward", way != "forward"]
            if r["access_type"] != "denied":
                if users and "bus" in users:  # buses may go where others may not
                    ways, bus = [w or t for w, t in zip(ways, to)], True
            elif way:
                ways = [w and not t for w, t in zip(ways, to)]
            else:
                price = max(price, 3)
        lines.append(flat(shapely.get_coordinates(shape)[:, ::-1]))
        factor.append(1 if bus else price), forward.append(ways[0]), back.append(ways[1])
    ways = Ways(lines, np.array(factor, float), np.array(forward), np.array(back), bend=150, reach=25, spare=15)
    ways.link()
    return ways


def costs(net, cost, here, there, most):
    """Cost of every way from one of the places at a stop to one of those at the next."""
    a, s, _ = map(np.array, zip(*here))
    b, t, _ = map(np.array, zip(*there))
    far = dijkstra(net, indices=a, limit=most + cost[b].max())[:, b]
    out = far + ((1 - s) * cost[a])[:, None] - ((1 - t) * cost[b])[None]
    same = a[:, None] == b[None]
    out[same] = ((t[None] - s[:, None]) * cost[a][:, None])[same]
    out[(out < 0) | (out > most)] = np.inf
    return out


def match(ways, stops, lines, guides):
    """The best way for every stretch between two stops of the lines: pair to (votes, points).
    Lines are (number of trips, stops). Where lines disagree, the one with more trips decides."""
    spots = flat(stops)
    places, legs, votes, lost = {}, {}, defaultdict(Counter), Counter()

    def leg(a, b):
        if (a, b) not in legs:
            for s in (a, b):
                if s not in places:
                    places[s] = ways.beside(spots[s])
            if not places[a] or not places[b]:
                return legs.setdefault((a, b))
            table = costs(*ways.lean(guides.get((a, b))), places[a], places[b], most(a, b))
            legs[a, b] = table if np.isfinite(table).any() else None
        return legs[a, b]

    def most(a, b):
        return 4 * math.hypot(*(spots[a] - spots[b])) + 2500

    def follow(trips, line):
        snap = [np.array([p[2] for p in places[s]]) for s in line]
        value, steps = snap[0], []
        for k in range(1, len(line)):
            # At a stop a vehicle may turn round, or go on from another track where nothing else is possible.
            best = int(np.argmin(value))
            moved = value[best] + ELSEWHERE + snap[k - 1]
            came = np.where(moved < value, best, np.arange(len(value)))
            table = np.minimum(value, moved)[:, None] + leg(line[k - 1], line[k])
            steps.append((came, np.argmin(table, 0)))
            value = np.min(table, 0) + snap[k]
        j = int(np.argmin(value))
        for a, b, (came, start) in zip(line[-2::-1], line[:0:-1], steps[::-1]):
            i = int(start[j])
            votes[a, b][places[a][i][:2], places[b][j][:2]] += trips
            j = int(came[i])

    for trips, line in lines:
        first = 0
        for k in range(1, len(line) + 1):
            if k == len(line) or leg(line[k - 1], line[k]) is None:
                if k - first > 1:
                    follow(trips, line[first:k])
                if k < len(line):
                    lost[line[k - 1], line[k]] += trips
                first = k
    # No track joins the places beside the stops: perhaps one does that passes a little farther away.
    for (a, b), trips in lost.items():
        here, there = (ways.beside(spots[s], wide=True) for s in (a, b))
        # Or one of the stops lies far from it. The one that is nearer to a track tells which track it is.
        first = ways.off(spots[a]) < ways.off(spots[b])
        for one, other in ((here, there), (here, ways.away(spots[b], here)) if first else (ways.away(spots[a], there), there)):
            if one and other:
                snap = np.add.outer(*([p[2] for p in places] for places in (one, other)))
                table = snap + costs(*ways.lean(guides.get((a, b))), one, other, most(a, b))
                i, j = np.unravel_index(np.argmin(table), table.shape)
                if np.isfinite(table[i, j]):
                    votes[a, b][one[i][:2], other[j][:2]] += trips
                    break
    return {p: (v.total(), draw(ways, guides.get(p), *max(v, key=v.get), most(*p))) for p, v in votes.items()}


def draw(ways, guide, here, there, most):
    """The points of the cheapest way between two places on the net."""
    (a, s), (b, t) = here, there
    if a == b and s <= t:
        return ways.part(a, s, t)
    net, cost = ways.lean(guide)
    before = dijkstra(net, indices=a, limit=most + cost[b], return_predecessors=True)[1]
    arcs = [b]
    while arcs[-1] != a:
        arcs.append(before[arcs[-1]])
    parts = [ways.part(a, s, 1), *(ways.part(c, 0, 1) for c in arcs[-2:0:-1]), ways.part(b, 0, t)]
    line = np.concatenate(parts)
    return line[np.append(True, np.abs(np.diff(line, axis=0)).max(1) > .01)]
