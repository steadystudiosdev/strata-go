#!/usr/bin/env python3
"""Prints a benchmark report (from scripts/device-bench.sh) in a few lines."""
import json
import sys

r = json.load(open(sys.argv[1]))
s, e = r["settings"], r["rendererAtEnd"]
print(f"{r['label']}  {r['device']} iOS {r['systemVersion']}  {r['date']}")
print(f"settled: {r['settled']} after {r['secondsToSettle']:.0f} s, thermal {r['thermalStateStart']} -> {r['thermalStateEnd']}"
      + (", LOW POWER MODE" if r["lowPowerMode"] else ""))
print(f"budget {s['maxObjects']:.0f} objects / {s['drawDistance']:.0f} m, shadows {s['shadows']}, sky light {s['skyLight']}"
      + (f", objects loaded within {s['loadDistance']:.0f} m" if s.get("loadDistance") else ""))
if r.get("objectsLoadedAtEnd") is not None:
    print(f"objects from the server: {r.get('objectsLoadedAtStart')} when measuring began, {r['objectsLoadedAtEnd']} at the end")
if r.get("lodChunks") is not None:
    print(f"far-away chunk models from the server: {r['lodChunks']}")
if r.get("memoryPeakMB") is not None:
    mb = lambda v: "?" if v is None else f"{v:.0f}"
    print(f"memory: {mb(r.get('memoryAtStartMB'))} MB when measuring began, {mb(r.get('memoryAtEndMB'))} MB at the end, "
          f"peak {mb(r['memoryPeakMB'])} MB")
print(f"renderer: {e['entities']} of {e['objects']} objects shown, {e['meshes']} meshes, {e['triangles']:,} triangles, "
      f"{e['textures']} textures, {e['lightmaps']} lightmaps, {e['loading']} loading, {e['failed']} failed")
for name in ("still", "orbit"):
    f = r[name]
    print(f"{name:>5}: {f['fps']:5.1f} fps  mean {f['meanMs']:.1f}  p50 {f['p50Ms']:.1f}  p90 {f['p90Ms']:.1f}  "
          f"p99 {f['p99Ms']:.1f}  max {f['maxMs']:.1f} ms  >25ms {f['over25Ms']}  >50ms {f['over50Ms']}  ({f['frames']} frames)")
    w = r.get(name + "Work")
    if w:
        print(f"       main thread: {w['updates']} object passes (slowest {w['slowestUpdateMs']:.1f}, total {w['updateMs']:.0f} ms), "
              f"{w['rebatches']} regroupings (slowest {w['slowestRebatchMs']:.1f}, total {w['rebatchMs']:.0f} ms)")

t = r.get("timeline", [])
if t and len(t[0]) >= 4:
    shown = [int(row[3]) for row in t]
    drops = sum(1 for a, b in zip(shown, shown[1:]) if b < a)
    print(f"objects shown over the run: min {min(shown)}, max {max(shown)}, fell {drops} times in {len(shown)} half seconds")
