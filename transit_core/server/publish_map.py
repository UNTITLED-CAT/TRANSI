#!/usr/bin/env python3
"""Puts the squares of build_squares.py into the release "map" of the repository at hand.

Usage: publish_map.py OUT_DIR    needs the command gh, signed in, inside a clone

The files come first and map.json last, so a phone never reads of a file that is not there yet. A
square that is not in OUT_DIR keeps its last file: X-Y.json and X-Y.far lie in the release too. The
files of the map before stay one more time, everything older goes.
"""
import json, os, re, subprocess, sys

from publish import gh

HERE = os.path.dirname(os.path.abspath(__file__))
TAG = "map"


def names(m):
    return {m["far"]["name"], *(s["name"] for s in m["squares"].values())}


def main(out):
    if gh("view", TAG, check=False).returncode:
        gh("create", TAG, "--prerelease", "--title", "Карта квадратами",
           "--notes", "Улицы, которые приложение загружает, пока вы листаете карту. Собираются автоматически.\n\n"
           "© OpenStreetMap contributors, Overture Maps Foundation, ODbL.")
    there = {a["name"] for a in json.loads(gh("view", TAG, "--json", "assets").stdout)["assets"]}
    notes = {n for n in there if re.fullmatch(r"\d+-\d+\.(json|far)", n)}
    fresh = {n for n in os.listdir(out) if re.fullmatch(r"\d+-\d+\.(json|far)", n)}
    for n in sorted(notes - fresh):
        gh("download", TAG, "--pattern", n, "--dir", out)
    before = set()
    if "map.json" in there:
        gh("download", TAG, "--pattern", "map.json", "--dir", out)
        with open(os.path.join(out, "map.json")) as f:
            before = names(json.load(f))
    subprocess.run((sys.executable, os.path.join(HERE, "build_squares.py"), "--index", out), check=True)
    with open(os.path.join(out, "map.json")) as f:
        now = names(json.load(f))
    new = sorted(now - there)
    missing = [n for n in new if not os.path.exists(os.path.join(out, n))]
    if missing:
        sys.exit(f"::error::The map names files that nobody has: {missing}")
    for n in new:
        gh("upload", TAG, os.path.join(out, n))
    for n in (*sorted(fresh), "map.json"):
        gh("upload", TAG, os.path.join(out, n), "--clobber")
    old = {n for n in there if n.endswith(".map")} - now - before
    for n in sorted(old):
        gh("delete-asset", TAG, n, "--yes")
    print(f"{len(new)} files are new, {len(old)} are gone")


if __name__ == "__main__":
    main(sys.argv[1])
