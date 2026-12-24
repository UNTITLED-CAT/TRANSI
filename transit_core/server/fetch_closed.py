#!/usr/bin/env python3
"""Finds tram tracks that are closed for works, and the stops on them: the map keeps showing them.

Usage: fetch_closed.py SEGMENT_PARQUET OUT_JSON

Overture leaves out tracks under construction, but OpenStreetMap has them as "railway=construction"
and the stops as "disused:railway=tram_stop". Every gap begins where a track in use ends, so only
small boxes around such ends are asked for, and then around the ends of what was found there.
A track that never was in use before, such as one of a new line, is left out.
Data: OpenStreetMap contributors, ODbL.
"""
import json, os, sys, time, urllib.request
import xml.etree.ElementTree as ET
from collections import Counter

import pyarrow as pa, pyarrow.compute as pc, pyarrow.parquet as pq
import shapely

sys.path.append(os.path.dirname(os.path.abspath(__file__)))  # python3 -I leaves this folder out
from build_streets import CITY

API = "https://api.openstreetmap.org/api/0.6/"
LOCAL = ("tram", "light_rail")
REACH = .0011, .0008  # degrees around an end, about 80 m


def ask(path):
    request = urllib.request.Request(API + path, headers={"User-Agent": "transit-core-app/0.1"})
    with urllib.request.urlopen(request, timeout=60) as r:
        body = r.read()
    time.sleep(1)  # the interface is there for editors: slowly, please
    return ET.fromstring(body)


def tags(x):
    return {t.get("k"): t.get("v") for t in x.iter("tag")}


def ends(segments, box):
    t = pq.read_table(segments, columns=["geometry", "class"])
    g = shapely.from_wkb(t.filter(pc.is_in(t["class"], pa.array(LOCAL)))["geometry"].to_numpy(zero_copy_only=False))
    at = lambda p: (round(p[0], 6), round(p[1], 6))
    used = Counter(at(p) for line in g for p in line.coords)
    w, s, e, n = box
    return [p for line in g for p in map(at, (line.coords[0], line.coords[-1]))
            if used[p] == 1 and w < p[0] < e and s < p[1] < n]


def was_in_use(way):
    return any(tags(v).get("railway") in LOCAL for v in ask(f"way/{way}/history").iter("way"))


def main(segments, target, box=CITY):
    todo, seen, tracks, new, stops = ends(segments, box), [], {}, set(), {}
    print(len(todo), "ends of tracks")
    while todo:
        x, y = todo.pop()
        if any(abs(x - a) < REACH[0] / 2 and abs(y - b) < REACH[1] / 2 for a, b in seen):
            continue
        seen.append((x, y))
        root = ask(f"map?bbox={x - REACH[0]:.6f},{y - REACH[1]:.6f},{x + REACH[0]:.6f},{y + REACH[1]:.6f}")
        where = {n.get("id"): (float(n.get("lon")), float(n.get("lat"))) for n in root.iter("node") if n.get("lat")}
        for n in root.iter("node"):
            k = tags(n)
            if k.get("disused:railway") == "tram_stop" and k.get("name"):
                stops[n.get("id")] = {"name": k["name"], "city": k.get("ref_name", k["name"]), "lon": where[n.get("id")][0],
                                      "lat": where[n.get("id")][1], "note": k.get("description", "")}
        for w in root.iter("way"):
            k, i = tags(w), w.get("id")
            if k.get("railway") != "construction" or k.get("construction:railway", k.get("construction")) not in LOCAL:
                continue
            if i in tracks or i in new:
                continue
            line = [where[n.get("ref")] for n in w.iter("nd") if n.get("ref") in where]
            if not was_in_use(i) and len(line) > 6:
                new.add(i)
                continue
            tracks[i] = line
            # Long tracks have stops far from their ends.
            todo += line[::4] + [line[-1]]
    json.dump({"tracks": list(tracks.values()), "stops": list(stops.values())}, open(target, "w"), ensure_ascii=False)
    print(len(seen), "boxes,", len(tracks), "closed tracks, new ones left out:", sorted(new))
    print(*(f"{s['city']}: {s['note']}" for s in stops.values()), sep="\n")


if __name__ == "__main__":
    main(*sys.argv[1:])
