#!/usr/bin/env python3
"""Builds the timetable and the ways of the lines in squares, which the app fetches around the places
that somebody uses and joins with those it has.

Usage: REGION=X-Y build_times.py WORK_DIR OUT_DIR [--gtfs DIR]    builds one square, a tile of zoom 9
       build_times.py --index OUT_DIR                             joins what was built to times.json

Which squares there are says squares.json, see build_squares.py --list. The file of a square holds four
cells, tiles of zoom 10 row by row, each with a pack as build_pack.py writes it and then the shapes of
build_shapes.py. A cell has every trip that stops in it, whole, and the ways that touch it. The app reads
one part by its place in the file.

times.json   format, the source of the timetable, its first and last day, and for each square: name, size of
             the file, sizes of the 8 parts. 0 is an empty part.
"""
import argparse, datetime, glob, hashlib, json, os, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.append(HERE)  # python3 -I leaves this folder out
import region

FORMAT = 1


def build(work, out, gtfs):
    import shapely
    import build_pack, build_region, build_shapes, overture
    from match_tracks import flat

    here = os.path.join(os.path.abspath(work), region.ID)
    os.makedirs(here, exist_ok=True), os.makedirs(out, exist_ok=True)
    os.environ["RELEASE"] = release = overture.release(overture.store())
    gtfs = os.path.abspath(gtfs) if gtfs else build_region.timetable(work)
    today = datetime.date.today()
    days = min(56, (build_region.last_day(gtfs) - today).days + 1)
    first, source = today - datetime.timedelta(days=1), build_pack.source(gtfs)

    trips, info = build_pack.picked(gtfs, first, days)
    pack, stops_file = os.path.join(here, "pack"), os.path.join(here, "stops.json")
    build_pack.write(pack, trips, info, first, days, source)
    with open(stops_file, "w") as f:
        build_region.run("dart", "run", "bin/stops.dart", pack, out=f)
    with open(stops_file) as f:
        table = json.load(f)
    ways = build_region.once(f"{here}/ways-{release}.parquet",
                             lambda path: build_region.script("fetch_ways.py", path))
    grid, names, own = build_shapes.drawn(build_region.drawn(f"{here}/drawn-{release}"), table)
    found = build_shapes.ways(table, ways, grid)
    lines = {pair: shapely.LineString(line) for pair, line in found.items()}
    number = {s: i for i, s in enumerate(build_pack.ordered(trips, info))}

    parts = []
    for y in (0, 1):
        for x in (0, 1):
            west, south, east, north = region.tile(region.TILE[0] * 2 + x, region.TILE[1] * 2 + y, 10)
            inside = {s for s, (_, _, lat, lon) in info.items() if south <= lat < north and west <= lon < east}
            own_trips = [t for t in trips if not inside.isdisjoint(t[6])]
            if not own_trips:
                parts += [b"", b""]
                continue
            files = [os.path.join(here, f"{x}-{y}.{kind}") for kind in ("pack", "shapes")]
            build_pack.write(files[0], own_trips, info, first, days, source)
            order = build_pack.ordered(own_trips, info)
            new = {number[s]: i for i, s in enumerate(order)}
            area = shapely.box(*flat([[south, west]])[0], *flat([[north, east]])[0])
            build_shapes.write(files[1], [table["stops"][number[s]] for s in order], {
                (new[a], new[b]): line for (a, b), line in found.items()
                if a in new and b in new and lines[a, b].intersects(area)
            }, names, own)
            for path in files:
                with open(path, "rb") as f:
                    parts.append(f.read())

    body = b"".join(parts)
    name = f"{region.ID}-{hashlib.sha256(body).hexdigest()[:12]}.times"
    with open(os.path.join(out, name), "wb") as f:
        f.write(body)
    with open(os.path.join(out, region.ID + ".times.json"), "w") as f:
        json.dump({"source": source, "from": today.isoformat(), "until": (today + datetime.timedelta(days=days - 1)).isoformat(),
                   "square": {"name": name, "size": len(body), "parts": [len(p) for p in parts]}}, f)
    print(f"{region.ID}: {len(body) / 1e6:.2f} MB,", *(f"{len(p) / 1e3:.0f}" for p in parts), "KB")


def index(out):
    """Squares of another timetable than the newest are left out: they do not fit the others."""
    rows = {}
    for path in sorted(glob.glob(f"{out}/[0-9]*-[0-9]*.times.json")):
        with open(path) as f:
            rows[os.path.basename(path).split(".")[0]] = json.load(f)
    if not rows:
        sys.exit("There are no squares")
    newest = max(rows.values(), key=lambda r: (r["from"], r["until"]))
    rows = {at: r for at, r in rows.items() if r["source"] == newest["source"]}
    with open(os.path.join(out, "times.json"), "w", encoding="utf-8") as f:
        json.dump({"format": FORMAT, "source": newest["source"], "from": newest["from"], "until": newest["until"],
                   "squares": {at: r["square"] for at, r in rows.items()}}, f, ensure_ascii=False, separators=(",", ":"))
    print(len(rows), "squares,", f"{sum(r['square']['size'] for r in rows.values()) / 1e6:.0f} MB")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--index"]:
        index(sys.argv[2])
    else:
        ap = argparse.ArgumentParser()
        ap.add_argument("work"), ap.add_argument("out"), ap.add_argument("--gtfs")
        a = ap.parse_args()
        if not region.TILE:
            ap.error("REGION must be a square, such as 267-175")
        build(a.work, a.out, a.gtfs)
