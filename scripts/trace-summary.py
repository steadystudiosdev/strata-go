#!/usr/bin/env python3
"""Summarises a Time Profiler table exported by `xctrace export` (see scripts/device-bench.sh).

Prints the busiest threads, then the functions with the most samples on top of the stack
(self time) and anywhere in the stack (total time), overall and for the main thread.
"""
import collections
import sys
import xml.etree.ElementTree as ET

TOP = 25
root = ET.parse(sys.argv[1]).getroot()

# xctrace writes each value once with an id and refers back to it with ref.
by_id = {}
for el in root.iter():
    if "id" in el.attrib:
        by_id[el.attrib["id"]] = el


def resolve(el):
    return by_id.get(el.attrib["ref"], el) if el is not None and "ref" in el.attrib else el


def weight_ns(row):
    w = resolve(row.find("weight"))
    try:
        return int(w.text)
    except (AttributeError, TypeError, ValueError):
        return 1_000_000  # Time Profiler samples every 1 ms.


thread_time = collections.Counter()
self_time = collections.Counter()
total_time = collections.Counter()
main_self = collections.Counter()
main_total = collections.Counter()
self_binary = collections.Counter()
app_total_unique = collections.Counter()
APP = "SubstrataClient"
grand = 0

for row in root.iter("row"):
    thread = resolve(row.find("thread"))
    tname = thread.attrib.get("fmt", "?") if thread is not None else "?"
    bt = row.find("backtrace")
    bt = resolve(bt if bt is not None else row.find("tagged-backtrace"))
    if bt is None:
        continue
    frames = [resolve(f) for f in bt.findall("frame")]
    frames = [f for f in frames if f is not None]
    names = [f.attrib.get("name", "?") for f in frames]
    binaries = [resolve(f.find("binary")) for f in frames]
    binaries = [b.attrib.get("name", "?") if b is not None else "?" for b in binaries]
    if not names:
        continue
    w = weight_ns(row)
    grand += w
    thread_time[tname] += w
    self_time[names[0]] += w
    self_binary[binaries[0]] += w
    for n in set(n for n, b in zip(names, binaries) if b == APP):
        app_total_unique[n] += w
    is_main = "Main Thread" in tname or "com.apple.main-thread" in tname
    if is_main:
        main_self[names[0]] += w
    for n in set(names):
        total_time[n] += w
        if is_main:
            main_total[n] += w


def show(title, counter, limit=TOP):
    print(f"\n{title}")
    for name, w in counter.most_common(limit):
        print(f"  {w / 1e6:9.0f} ms {100 * w / grand:5.1f}%  {name[:150]}")


print(f"{grand / 1e6:.0f} ms of samples")
show("Threads", thread_time, 12)
show("Self time by library", self_binary, 15)
show("Self time, all threads", self_time)
show("Total time, all threads", total_time)
show("Self time, main thread", main_self)
show("Total time, main thread", main_total)
show("Total time in the app's own code (Swift packages are linked into the app)", app_total_unique)
