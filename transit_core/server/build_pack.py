#!/usr/bin/env python3
"""Builds the offline timetable pack of one region from a GTFS folder.

Usage: build_pack.py GTFS_DIR OUT_FILE --start 2026-12-23 [--days 14]

The environment variable REGION names the region, see regions.json. The pack holds every trip
that serves at least two stops within its radius, plus every train that serves at least two
stops inside its rail box. The binary format is described
in lib/src/timetable.dart, which reads it.
"""
import argparse, datetime, gzip, json, os, re, sys, time

import duckdb

sys.path.append(os.path.dirname(os.path.abspath(__file__)))  # python3 -I leaves this folder out
import region


def varint(out, n):
    if n < 0:
        raise ValueError("negative number in an unsigned column")
    while n > 127:
        out.append(n & 127 | 128)
        n >>= 7
    out.append(n)


def signed(out, n):
    varint(out, n << 1 if n >= 0 else (-n << 1) - 1)


def text(out, s):
    b = s.encode("utf-8")
    varint(out, len(b))
    out += b


class Table:
    """Gives each distinct value a number, in order of first use."""

    def __init__(self):
        self.index, self.rows = {}, []

    def add(self, value):
        if value not in self.index:
            self.index[value] = len(self.rows)
            self.rows.append(value)
        return self.index[value]


def clean_line(name, long_name):
    name = re.sub(r"\s+", " ", (name or "").strip()) or (long_name or "").strip() or "?"
    first, _, second = name.partition(" ")
    return first if first == second else name  # the source has names such as "EC EC"


def picked(gtfs, first, days):
    """Every trip of the region, longest first, and what is known of its stops."""
    lat, lon = region.LAT, region.LON
    s, w, n, e = region.RAIL_BOX
    c = duckdb.connect()
    c.execute("set preserve_insertion_order=false")
    csv = lambda f: f"read_csv('{os.path.join(gtfs, f)}.txt', all_varchar=true, header=true)"
    c.execute(f"""create table stops as select stop_id, stop_name, coalesce(parent_station, stop_id) parent,
        stop_lat::double lat, stop_lon::double lon from {csv('stops')}""")
    inside = f"""2*6371*asin(sqrt(pow(sin(radians(lat-{lat})/2),2)
          + cos(radians(lat))*cos(radians({lat}))*pow(sin(radians(lon-{lon})/2),2))) < {region.RADIUS}"""
    if region.TILE:
        # A square has whatever stops in it, if only once: its neighbour has the rest.
        inside = f"lat between {s} and {n} and lon between {w} and {e}"
    c.execute(f"""create table near as select stop_id, {inside} city,
        lat between {s} and {n} and lon between {w} and {e} box from stops""")
    c.execute("delete from near where not city and not box")

    weekday = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    masks = {}
    for i in range(days + 1):
        d = first + datetime.timedelta(days=i)
        day = d.strftime("%Y%m%d")
        for (sid,) in c.execute(f"""
            with x as (select service_id, exception_type t from {csv('calendar_dates')} where date = '{day}')
            select service_id from {csv('calendar')} where {weekday[d.weekday()]} = '1'
              and '{day}' between start_date and end_date and service_id not in (select service_id from x where t = '2')
            union select service_id from x where t = '1'""").fetchall():
            masks[sid] = masks.get(sid, 0) | 1 << i
    c.execute("create table mask(service_id varchar, mask bigint)")
    c.executemany("insert into mask values (?, ?)", list(masks.items()))

    c.execute(f"""create table picked as
        with t as (select trip_id, count(*) filter(city) city, count(*) filter(box) box
                   from {csv('stop_times')} join near using(stop_id) group by 1)
        select t.trip_id, r.route_short_name, r.route_long_name, r.route_type::int route_type, g.agency_name, m.mask
        from t join {csv('trips')} using(trip_id) join {csv('routes')} r using(route_id)
          left join {csv('agency')} g using(agency_id) join mask m using(service_id)
        where t.city >= {1 if region.TILE else 2} or (t.box >= 2 and r.route_type = '2')""")
    c.execute(f"""create table calls as select trip_id, stop_sequence::int seq, arrival_time, departure_time, stop_id,
        coalesce(pickup_type, '0') <> '1' board, coalesce(drop_off_type, '0') <> '1' alight
        from {csv('stop_times')} semi join picked using(trip_id)""")
    sec = lambda x: f"(split_part({x},':',1)::int*3600 + split_part({x},':',2)::int*60 + split_part({x},':',3)::int)"
    trips = c.execute(f"""select p.trip_id, any_value(route_short_name), any_value(route_long_name), any_value(route_type),
          any_value(agency_name), any_value(mask), list(stop_id order by seq), list({sec('arrival_time')} order by seq),
          list({sec('departure_time')} order by seq), list(board order by seq), list(alight order by seq), list(seq order by seq)
        from picked p join calls using(trip_id) group by 1 having count(*) >= 2""").fetchall()
    info = {r[0]: r[1:] for r in c.execute(
        "select stop_id, stop_name, parent, lat, lon from stops semi join calls using(stop_id)").fetchall()}

    # The same run can be listed by two operators under different trips. One copy is kept per day.
    place = {i: (round(v[2], 3), round(v[3], 3)) for i, v in info.items()}
    seen, unique, doubled = {}, [], 0
    for t in sorted(trips, key=lambda t: (-len(t[6]), t[0])):
        line = clean_line(t[1], t[2])
        key = (line, place[t[6][0]], t[8][0], place[t[6][-1]], t[7][-1])
        mask = t[5] & ~seen.get(key, 0)
        seen[key] = seen.get(key, 0) | t[5]
        if mask != t[5]:
            doubled += 1
        if mask:
            unique.append((*t[:5], mask, *t[6:], line))
    print(f"{doubled} doubled listings trimmed")
    return unique, info


def source(gtfs):
    with open(os.path.join(gtfs, "feed_info.txt"), encoding="utf-8-sig") as f:
        return f.read().strip().splitlines()[-1][:300]


def ordered(trips, info):
    """The stops of some trips in the order of their numbers."""
    return sorted({s for t in trips for s in t[6]}, key=lambda i: (info[i][1], info[i][0], i))


def write(path, trips, info, first, days, source):
    order = ordered(trips, info)
    number = {s: i for i, s in enumerate(order)}
    strings, lines, patterns, profiles, mask_table = Table(), Table(), Table(), Table(), Table()
    rows = []
    for t in trips:
        tid, _, _, kind, agency, mask, stops, arr, dep, board, alight, seq, line = t
        li = lines.add((strings.add(line), kind, strings.add(agency or "")))
        flags = tuple((0 if b else 1) | (0 if x else 2) for b, x in zip(board, alight))
        pi = patterns.add((li, strings.add(info[stops[-1]][0]), tuple(number[s] for s in stops), flags, tuple(seq)))
        steps = []
        for k in range(1, len(stops)):
            steps += [arr[k] - dep[k - 1], dep[k] - arr[k]]
        rows.append((pi, dep[0], profiles.add(tuple(steps)), mask_table.add(mask), tid))
    rows.sort()

    names = [strings.add(info[s][0]) for s in order]
    parents = {p: i for i, p in enumerate(sorted({info[s][1] for s in order}))}
    out = bytearray()
    text(out, json.dumps({
        "format": 1, "firstDay": first.isoformat(), "days": days + 1, "zone": "Europe/Berlin",
        "source": source,
        "credit": "DELFI e.V., gtfs.de (CC BY 4.0), OpenStreetMap contributors",
    }, ensure_ascii=False))
    varint(out, len(strings.rows))
    for x in strings.rows:
        text(out, x)
    varint(out, len(order))
    plat = plon = 0
    for s, name in zip(order, names):
        y, x = round(info[s][2] * 1e5), round(info[s][3] * 1e5)
        varint(out, name), varint(out, parents[info[s][1]]), signed(out, y - plat), signed(out, x - plon), text(out, s)
        plat, plon = y, x
    varint(out, len(lines.rows))
    for name, kind, agency in lines.rows:
        varint(out, name), varint(out, kind), varint(out, agency)
    varint(out, len(patterns.rows))
    for li, head, stops, flags, seq in patterns.rows:
        varint(out, li), varint(out, head), varint(out, len(stops))
        prev = 0
        for x in stops:
            signed(out, x - prev)
            prev = x
        prev = 0
        for f, q in zip(flags, seq):
            varint(out, (q - prev) << 2 | f)
            prev = q
    varint(out, len(profiles.rows))
    for steps in profiles.rows:
        varint(out, len(steps))
        for x in steps:
            signed(out, x)
    varint(out, len(mask_table.rows))
    for m in mask_table.rows:
        varint(out, m)
    varint(out, len(rows))
    pp = pt = 0
    for pi, t0, prof, m, tid in rows:
        if pi != pp:
            pt = 0
        varint(out, pi - pp), signed(out, t0 - pt), varint(out, prof), varint(out, m), text(out, tid)
        pp, pt = pi, t0
    packed = gzip.compress(bytes(out), 9, mtime=0)
    with open(path + ".part", "wb") as f:
        f.write(packed)
    os.replace(path + ".part", path)
    print(f"{len(rows)} trips, {len(order)} stops, {len(lines.rows)} lines, {len(patterns.rows)} patterns, "
          f"{len(packed)/1e6:.2f} MB")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("gtfs"), ap.add_argument("out")
    ap.add_argument("--start", required=True)
    ap.add_argument("--days", type=int, default=14)
    a = ap.parse_args()
    if not 1 <= a.days <= 56:
        ap.error("--days must be between 1 and 56")
    began = time.time()
    # The day before is included: its trips after midnight still run on the first day.
    first = datetime.date.fromisoformat(a.start) - datetime.timedelta(days=1)
    write(a.out, *picked(a.gtfs, first, a.days), first, a.days, source(a.gtfs))
    print(f"{time.time()-began:.0f} s")


if __name__ == "__main__":
    main()
