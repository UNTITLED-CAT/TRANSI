#!/usr/bin/env python3
"""Builds everything the app needs for one region, ready to be put on a web server.

Usage: REGION=karlsruhe build_region.py WORK_DIR OUT_DIR [--gtfs DIR]
       build_region.py --catalog OUT_DIR

WORK_DIR keeps what was fetched. The timetable of Germany is fetched when it is older than the one
at its source; tracks and streets stay as long as Overture has no newer release. OUT_DIR gets three
files with their fingerprint in the name, and REGION.json that describes them. A file is written
completely before REGION.json names it. --catalog joins these descriptions to catalog.json, which is
the only thing the app has to ask for.

Needs Dart, and Python with duckdb, numpy, pyarrow, scipy and shapely 2.
"""
import argparse, datetime, glob, gzip, hashlib, json, os, shutil, subprocess, sys, time, urllib.error, urllib.request, zipfile
from zoneinfo import ZoneInfo

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.append(HERE)  # python3 -I leaves this folder out
import region

GTFS = "https://download.gtfs.de/germany/free/latest.zip"
TRANSITOUS = "https://api.transitous.org/api/v6/map/trips"
AGENT = {"User-Agent": "transit-core-app/0.1"}
FORMAT = 1
KINDS = ("pack", "shapes", "streets")


def run(*command, out=None):
    print("+", *(os.path.basename(c) if os.path.isabs(c) else c for c in command), flush=True)
    subprocess.run(command, check=True, stdout=out, cwd=os.path.dirname(HERE))


def script(name, *args):
    run(sys.executable, os.path.join(HERE, name), *args)


def once(path, make):
    """Makes a file unless it is there. A broken attempt leaves nothing that looks finished."""
    if not os.path.exists(path):
        make(path + ".new")
        os.replace(path + ".new", path)
    return path


def timetable(work):
    """The folder with the newest timetable of Germany."""
    with urllib.request.urlopen(urllib.request.Request(GTFS, headers=AGENT, method="HEAD"), timeout=60) as r:
        stamp = datetime.datetime.strptime(r.headers["Last-Modified"], "%a, %d %b %Y %H:%M:%S %Z").strftime("%Y%m%d%H%M")
    folder = os.path.join(work, "gtfs-" + stamp)
    if not os.path.exists(folder):
        shutil.rmtree(folder + ".new", ignore_errors=True)
        with urllib.request.urlopen(urllib.request.Request(GTFS, headers=AGENT), timeout=60) as r:
            with open(folder + ".zip", "wb") as f:
                shutil.copyfileobj(r, f, 1 << 20)
        with zipfile.ZipFile(folder + ".zip") as z:
            z.extractall(folder + ".new")
        os.remove(folder + ".zip")
        os.replace(folder + ".new", folder)
    return folder


def last_day(gtfs):
    """The last day on which most services of the timetable are still known."""
    import duckdb
    days = duckdb.execute(f"""select end_date, count(*) from read_csv('{gtfs}/calendar.txt', all_varchar=true)
                              group by 1 order by 1 desc""").fetchall()
    total, seen = sum(n for _, n in days), 0
    for day, n in days:
        seen += n
        if seen >= total / 5:
            return datetime.datetime.strptime(day, "%Y%m%d").date()


def drawn(folder):
    """What Transitous knows about lines in the city: their colours, and some of their ways."""
    os.makedirs(folder, exist_ok=True)
    day = datetime.date.today()
    day += datetime.timedelta(days=(1 - day.weekday()) % 7 or 7)  # a Tuesday

    def ask(box, begin):
        w, s, e, n = box
        to = lambda t: t.astimezone(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:00Z")
        url = (f"{TRANSITOUS}?zoom=15&min={s:.4f},{w:.4f}&max={n:.4f},{e:.4f}&startTime={to(begin)}"
               f"&endTime={to(begin + datetime.timedelta(minutes=20))}&precision=5")
        time.sleep(3)
        try:
            request = urllib.request.Request(url, headers={**AGENT, "Accept-Encoding": "gzip"})
            with urllib.request.urlopen(request, timeout=120) as r:
                body = r.read()
                return json.loads(gzip.decompress(body) if r.headers.get("Content-Encoding") == "gzip" else body)
        except urllib.error.HTTPError as problem:
            if problem.code != 422 or e - w < .05:
                raise
        # Too many trips for one answer.
        x, y = (w + e) / 2, (s + n) / 2
        return [t for part in ((w, s, x, y), (x, s, e, y), (w, y, x, n), (x, y, e, n)) for t in ask(part, begin)]

    for hour in (8, 13, 22):
        def make(path, begin=datetime.datetime(day.year, day.month, day.day, hour, tzinfo=ZoneInfo("Europe/Berlin"))):
            with open(path, "w") as f:
                json.dump(ask(region.DETAIL[0], begin), f)
        once(f"{folder}/{hour:02}.json", make)
    return sorted(glob.glob(f"{folder}/*.json"))


def build(work, out, gtfs):
    import overture
    work, out = os.path.abspath(work), os.path.abspath(out)
    here = os.path.join(work, region.ID)
    os.makedirs(here, exist_ok=True), os.makedirs(out, exist_ok=True)
    os.environ["RELEASE"] = release = overture.release(overture.store())
    gtfs = os.path.abspath(gtfs) if gtfs else timetable(work)

    pack, stops, shapes = (os.path.join(here, f) for f in ("pack", "stops.json", "shapes"))
    today = datetime.date.today()
    days = min(56, (last_day(gtfs) - today).days + 1)
    script("build_pack.py", gtfs, pack, "--start", today.isoformat(), "--days", str(days))
    with open(stops, "w") as f:
        run("dart", "run", "bin/stops.dart", pack, out=f)
    ways = once(f"{here}/ways-{release}.parquet", lambda path: script("fetch_ways.py", path))
    script("build_shapes.py", stops, shapes, ways, *drawn(f"{here}/drawn-{release}"))

    def streets(path):
        data = os.path.join(here, "streets-data")
        shutil.rmtree(data, ignore_errors=True)
        os.makedirs(data)
        script("build_streets.py", "--fetch", data)
        script("fetch_closed.py", f"{data}/segment.parquet", f"{data}/closed.json")
        script("build_streets.py", data, path)
        shutil.rmtree(data)
    streets = once(f"{here}/streets-{release}", streets)

    files = {}
    for kind, path in zip(KINDS, (pack, shapes, streets)):
        with open(path, "rb") as f:
            body = f.read()
        print_ = hashlib.sha256(body).hexdigest()
        name = f"{region.ID}-{print_[:12]}.{kind}"
        shutil.copyfile(path, os.path.join(out, name))
        files[kind] = {"name": name, "size": len(body), "sha256": print_}
    entry = {
        "id": region.ID, "name": region.NAME, "prefixes": region.PREFIXES, "center": [region.LAT, region.LON],
        "radius": region.RADIUS, "rail_box": region.RAIL_BOX,
        "from": today.isoformat(), "until": (today + datetime.timedelta(days=days - 1)).isoformat(),
        "files": files,
    }
    path = os.path.join(out, region.ID + ".json")
    with open(path + ".new", "w", encoding="utf-8") as f:
        json.dump(entry, f, ensure_ascii=False, indent=1)
    os.replace(path + ".new", path)
    print(region.ID, entry["from"], "to", entry["until"], *(f"{k} {v['size'] / 1e6:.2f} MB" for k, v in files.items()))


def catalog(out):
    """Joins the regions to one list, in the order of regions.json."""
    rows = []
    for i in region.ALL:
        path = os.path.join(out, i + ".json")
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                rows.append(json.load(f))
    made = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    path = os.path.join(out, "catalog.json")
    with open(path + ".new", "w", encoding="utf-8") as f:
        json.dump({"format": FORMAT, "made": made, "regions": rows}, f, ensure_ascii=False, separators=(",", ":"))
    os.replace(path + ".new", path)
    print("catalog of", len(rows), "regions:", *(r["id"] for r in rows))


if __name__ == "__main__":
    if sys.argv[1:2] == ["--catalog"]:
        catalog(sys.argv[2])
    else:
        ap = argparse.ArgumentParser()
        ap.add_argument("work"), ap.add_argument("out"), ap.add_argument("--gtfs")
        a = ap.parse_args()
        build(a.work, a.out, a.gtfs)
