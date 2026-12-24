#!/usr/bin/env python3
"""Puts the files of build_region.py into the release "data" of the repository at hand.

Usage: publish.py OUT_DIR    needs the command gh, signed in, inside a clone

The files come first and catalog.json last, so a phone never reads of a file that is not there yet.
Regions that are not in OUT_DIR keep what they have. The files of the catalog before stay one more
time, for phones that read it a moment ago, everything older goes.
"""
import json, os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
TAG = "data"


def gh(*args, check=True):
    done = subprocess.run(("gh", "release", *args), capture_output=True, text=True)
    if check and done.returncode:
        # GitHub shows such a line beside the job.
        sys.exit(f"::error::gh release {args[0]}: {done.stderr.strip()}")
    return done


def names(regions):
    return {f["name"] for r in regions for f in r["files"].values()}


def main(out):
    if gh("view", TAG, check=False).returncode:
        gh("create", TAG, "--prerelease", "--title", "Данные регионов",
           "--notes", "Расписания, линии пути и карты, которые загружает приложение. Собираются автоматически.\n\n"
           "Расписание: DELFI e.V. через gtfs.de, CC BY 4.0. "
           "Карта и линии пути: © OpenStreetMap contributors, Overture Maps Foundation, ODbL.")
    there = {a["name"] for a in json.loads(gh("view", TAG, "--json", "assets").stdout)["assets"]}
    before = []
    if "catalog.json" in there:
        with tempfile.TemporaryDirectory() as folder:
            gh("download", TAG, "--pattern", "catalog.json", "--dir", folder)
            with open(os.path.join(folder, "catalog.json"), encoding="utf-8") as f:
                before = json.load(f)["regions"]
    for r in before:
        path = os.path.join(out, r["id"] + ".json")
        if not os.path.exists(path):
            with open(path, "w", encoding="utf-8") as f:
                json.dump(r, f, ensure_ascii=False)
    subprocess.run((sys.executable, os.path.join(HERE, "build_region.py"), "--catalog", out), check=True)
    with open(os.path.join(out, "catalog.json"), encoding="utf-8") as f:
        now = json.load(f)["regions"]

    fresh = sorted(names(now) - there)
    missing = [n for n in fresh if not os.path.exists(os.path.join(out, n))]
    if missing:
        sys.exit(f"The catalog names files that nobody has: {missing}")
    if fresh:
        gh("upload", TAG, *(os.path.join(out, n) for n in fresh))
    gh("upload", TAG, os.path.join(out, "catalog.json"), "--clobber")
    old = there - names(now) - names(before) - {"catalog.json"}
    for n in sorted(old):
        gh("delete-asset", TAG, n, "--yes")
    print(f"{len(fresh)} files are new, {len(old)} are gone")


if __name__ == "__main__":
    main(sys.argv[1])
