#!/usr/bin/env python3
"""Fetches the tracks and streets for server/build_shapes.py out of the open Overture Maps data.

Usage: fetch_ways.py OUT_PARQUET

Reads only the parts of the public files that touch the boxes of the region, see regions.json. Trains go far beyond the
region, so their tracks come from a wider box than the streets, which only buses need.
Data: OpenStreetMap contributors and Overture Maps Foundation, ODbL.
"""
import os, sys
from concurrent.futures import ThreadPoolExecutor

import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.fs as fs
import pyarrow.parquet as pq

sys.path.append(os.path.dirname(os.path.abspath(__file__)))  # python3 -I leaves this folder out
import overture, region

RAILS, STREETS = region.RAIL_WAYS, region.BUS_WAYS
COLUMNS = ["geometry", "subtype", "class", "rail_flags", "road_flags", "access_restrictions"]
KINDS = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential", "living_street",
         "service", "unknown", "pedestrian", "track"]


def touches(box, side):
    west, south, east, north = box
    return side("xmin") <= east, side("xmax") >= west, side("ymin") <= north, side("ymax") >= south


def main():
    store = overture.store()
    root = fs.FileSelector(f"{overture.BUCKET}{overture.release(store)}/theme=transportation/type=segment/")

    def groups(path):
        meta = pq.ParquetFile(store.open_input_file(path)).metadata
        at = {meta.schema.column(i).path: i for i in range(meta.num_columns)}
        for g in range(meta.num_row_groups):
            stat = {k: meta.row_group(g).column(at["bbox." + k]).statistics for k in ("xmin", "xmax", "ymin", "ymax")}
            if all(touches(RAILS, lambda k: stat[k].min if k.endswith("min") else stat[k].max)):
                yield path, g

    def read(job):
        path, g = job
        t = pq.ParquetFile(store.open_input_file(path)).read_row_groups([g], columns=COLUMNS + ["bbox"])
        side = lambda k: pc.struct_field(t["bbox"], k)
        keep = [pc.and_(pc.and_(*c[:2]), pc.and_(*c[2:])) for c in (
            [pc.less_equal(side(a), b) if a.endswith("min") else pc.greater_equal(side(a), b)
             for a, b in zip(("xmin", "xmax", "ymin", "ymax"), (box[2], box[0], box[3], box[1]))]
            for box in (RAILS, STREETS))]
        rail = pc.and_(pc.equal(t["subtype"], "rail"), keep[0])
        road = pc.and_(pc.is_in(t["class"], pa.array(KINDS)), pc.and_(pc.equal(t["subtype"], "road"), keep[1]))
        return t.filter(pc.or_(rail, road)).drop_columns(["bbox"])

    with ThreadPoolExecutor(8) as pool:
        files = [f.path for f in store.get_file_info(root) if f.path.endswith(".parquet")]
        jobs = [j for found in pool.map(lambda p: list(groups(p)), files) for j in found]
        print(len(jobs), "parts to read", flush=True)
        parts = list(pool.map(read, jobs))
    table = pa.concat_tables(parts, promote_options="permissive")
    pq.write_table(table, sys.argv[1])
    print(table.num_rows, "tracks and streets,", os.path.getsize(sys.argv[1]) >> 20, "MB")


if __name__ == "__main__":
    main()
