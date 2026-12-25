#!/usr/bin/env python3
"""Formats OpenSearch responses for demo/queries.sh.

Kept separate so queries.sh stays readable as a list of OpenSearch queries,
which is the part worth showing an audience.
"""
import json
import sys

mode = sys.argv[1]
try:
    d = json.load(sys.stdin)
except json.JSONDecodeError:
    print("    (no response - is OpenSearch up?)")
    sys.exit(0)

if isinstance(d, dict) and "error" in d:
    print(f"    error: {d['error'].get('type')}: {d['error'].get('reason')}")
    sys.exit(0)

aggs = d.get("aggregations", {})
total = d.get("hits", {}).get("total", {}).get("value", 0)


def buckets(name):
    return aggs.get(name, {}).get("buckets", [])


if mode == "count":
    print(json.dumps(d.get("count", 0)))

elif mode == "by_source":
    print(f"  total clean documents: {total}")
    for b in buckets("by_source"):
        fmts = ", ".join(f["key"] for f in b["formats"]["buckets"])
        print(f"    {b['key']:<26} {b['doc_count']:>5}   ({fmts})")

elif mode == "terms":
    width = int(sys.argv[2]) if len(sys.argv) > 2 else 40
    for b in buckets("p") or buckets("n") or buckets("why"):
        print(f"    {b['key']:<{width}} {b['doc_count']:>5}")

elif mode == "nested_platform":
    for b in buckets("c"):
        print(f"    {b['key']:<40} {b['doc_count']:>5}")
        for p in b["p"]["buckets"]:
            print(f"      - {p['key']:<36} {p['doc_count']:>5}")

elif mode == "encodings":
    for b in buckets("g"):
        srcs = ", ".join(s["key"] for s in b["src"]["buckets"])
        print(f"    {b['key']:<18} {b['doc_count']:>5}   from: {srcs}")

elif mode == "geo":
    print(f"    footprints intersecting the box: {total}")
    for b in buckets("by_source"):
        print(f"      {b['key']:<26} {b['doc_count']:>5}")
    if d.get("hits", {}).get("hits"):
        print("    most recent five:")
    for h in d.get("hits", {}).get("hits", []):
        s = h["_source"]
        cc = s.get("cloud_cover")
        cc = "n/a" if cc is None else f"{cc:.1f}%"
        print(f"      {s.get('datetime','?')[:19]}  {s.get('platform','?'):<22} "
              f"cloud={cc:<7} {str(s.get('scene_id',''))[:42]}")

elif mode == "cloud_stats":
    for b in buckets("by_constellation"):
        c = b["cloud"]
        avg = "n/a" if c.get("avg") is None else f"{c['avg']:.1f}"
        mn = "n/a" if c.get("min") is None else f"{c['min']:.1f}"
        mx = "n/a" if c.get("max") is None else f"{c['max']:.1f}"
        print(f"    {b['key']:<20} n={b['doc_count']:<5} avg={avg:<6} "
              f"min={mn:<6} max={mx:<6} under-10%: {b['clear']['doc_count']}")

elif mode == "rejected":
    if total == 0:
        print("    none - every footprint that reached OpenSearch was accepted.")
    else:
        print(f"    {total} document(s) with an unindexable footprint:")
        for h in d.get("hits", {}).get("hits", []):
            s_ = h["_source"]
            print(f"      {str(s_.get('source')):<24} enc={s_.get('raw_geometry_encoding'):<18} "
                  f"bbox={s_.get('bbox')}")

elif mode == "quarantine":
    if total == 0:
        print("    nothing quarantined - every record from all four catalogues was usable.")
        print("    (Break a source on purpose to see this path: point a poller at a")
        print("     collection with no footprints, or narrow a date filter to nothing.)")
    else:
        for b in buckets("why"):
            print(f"    {b['key']:<34} {b['doc_count']:>5}")
        print("    sample:")
        for h in d.get("hits", {}).get("hits", []):
            s = h["_source"]
            print(f"      {str(s.get('source')):<24} {s.get('quarantine_reasons')}"
                  f"  raw_datetime={s.get('raw_datetime')!r}")

elif mode == "compare":
    # One document, raw values beside normalised values.
    for h in d.get("hits", {}).get("hits", []):
        s = h["_source"]
        print(f"    source        : {s.get('source')}  ({s.get('source_format')})")
        print(f"    scene_id      : {s.get('scene_id')}")
        print(f"    {'':<14}{'RAW, as the catalogue sent it':<44}NORMALISED")
        rows = [
            ("platform", s.get("raw_platform", "(field absent)"), s.get("platform")),
            ("datetime", s.get("raw_datetime"), s.get("datetime")),
            ("cloud_cover", s.get("raw_cloud_cover", "(absent)"), s.get("cloud_cover")),
            ("geometry", s.get("raw_geometry_encoding"),
             f"geo_shape {s.get('geometry', {}).get('type')}"),
        ]
        for label, raw, norm in rows:
            print(f"      {label:<12}{str(raw)[:42]:<44}{norm}")
        print(f"      {'fixes':<12}{'':<44}{s.get('ingest_notes')}")
        print()
