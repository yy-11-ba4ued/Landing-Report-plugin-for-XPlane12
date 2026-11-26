#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
build_runway_index.py — generate the runway index used by LandingReport.lua
from the apt.dat files of a local X-Plane 11/12 installation.

Usage:
    python build_runway_index.py "<X-Plane root>" [output file]
Output (default):
    ./LandingReport_data/RunwayIndex.txt

Copy the result next to the script:
    <XP>/Resources/plugins/FlyWithLua/Scripts/LandingReport_data/RunwayIndex.txt
The index is derived from Laminar Research scenery data, so it is not shipped
with this repository - every user generates it from their own installation.

Row format (pipe separated, split directly by Lua):
    icao|name|idA|latA|lonA|idB|latB|lonB|len_m|width_m|elevA_ft|surf

Notes:
    * Airports are overridden in scenery_packs.ini priority order, matching X-Plane.
    * Only apt.dat format 1200 (XP12 global default airports).
    * Coordinates are written with 6 decimals (~0.1 m), enough for offsets.
"""

import io
import math
import os
import sys

EARTH_R = 6371000.0


def haversine_m(lat1, lon1, lat2, lon2):
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * EARTH_R * math.asin(min(1.0, math.sqrt(a)))


def scenery_packs(xp_root):
    """返回 [(相对路径, 是否全局机场)]，顺序 = 优先级从高到低。"""
    ini = os.path.join(xp_root, "Custom Scenery", "scenery_packs.ini")
    packs = []
    if not os.path.exists(ini):
        return packs
    with io.open(ini, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            line = line.strip()
            if line.startswith("SCENERY_PACK_DISABLED"):
                continue
            if not line.startswith("SCENERY_PACK "):
                continue
            entry = line[len("SCENERY_PACK "):].strip()
            if entry == "*GLOBAL_AIRPORTS*":
                packs.append((os.path.join("Global Scenery", "Global Airports"), True))
            else:
                packs.append((entry.replace("/", os.sep), False))
    return packs


def parse_apt_dat(path, airports):
    """解析一个 apt.dat，机场级覆盖写入 airports[icao] = {name, runways[]}"""
    try:
        f = io.open(path, "r", encoding="utf-8", errors="ignore")
    except OSError:
        return 0, 0

    cur = None
    icao_hint = ""
    name = ""
    runways = []
    count = 0
    legacy_101 = 0

    def flush():
        nonlocal cur, icao_hint, name, runways
        if cur is None:
            return
        key = cur or icao_hint
        if key and runways:
            airports[key] = {"name": name, "runways": runways}
        cur = None
        icao_hint = ""
        name = ""
        runways = []

    for raw in f:
        if not raw:
            continue
        code = raw[:4]
        if code.startswith("1 ") and not code.startswith("10") and not code.startswith("11") \
                and not code.startswith("12") and not code.startswith("13") \
                and not code.startswith("14") and not code.startswith("15") \
                and not code.startswith("16") and not code.startswith("17") \
                and not code.startswith("18") and not code.startswith("19"):
            flush()
            t = raw.split()
            icao_hint = ""
            name = ""
            if len(t) >= 6:
                cand = t[4].strip().upper()
                if len(cand) == 4 and cand.isalnum():
                    icao_hint = cand
                name = " ".join(t[5:]).strip()
            continue
        if cur is None and raw.startswith("1302 "):
            t = raw.split(None, 2)
            if len(t) >= 3 and t[1] == "icao_code":
                v = t[2].strip().upper()
                if v:
                    cur = v
                continue
        if raw.startswith("1302 "):
            t = raw.split(None, 2)
            if len(t) >= 3 and t[1] == "icao_code":
                v = t[2].strip().upper()
                if v:
                    cur = v
            continue
        if raw.startswith("100 "):
            t = raw.split()
            if len(t) < 9:
                continue
            width = t[1]
            surf = t[2]
            rest = t[8:]
            ends = []
            if len(rest) == 18:
                ends = [rest[0:9], rest[9:18]]
            elif len(rest) == 16:
                ends = [rest[0:8], rest[8:16]]
            elif len(rest) == 9:
                ends = [rest[0:9]]
            elif len(rest) == 8:
                ends = [rest[0:8]]
            if not ends:
                continue
            parsed = []
            for e in ends:
                try:
                    parsed.append((e[0], float(e[1]), float(e[2]), e[3] if len(e) > 3 else "0"))
                except ValueError:
                    continue
            if len(parsed) == 2:
                runways.append({"a": parsed[0], "b": parsed[1], "width": width, "surf": surf})
                count += 1
            else:
                legacy_101 += 1
            continue
        if raw.startswith("101 "):
            legacy_101 += 1
            continue
    flush()
    f.close()
    return count, legacy_101


def main():
    if len(sys.argv) < 2:
        print("usage: python build_runway_index.py <X-Plane root> [output file]")
        print('example: python build_runway_index.py "D:\\\\X-Plane 12"')
        sys.exit(2)
    xp_root = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.getcwd(), "LandingReport_data", "RunwayIndex.txt")

    airports = {}
    total_rows = 0
    legacy = 0

    packs = scenery_packs(xp_root)
    # 先处理低优先级的（列表末尾），后处理高优先级的（列表开头），实现覆盖
    for rel, is_global in reversed(packs):
        apt = os.path.join(xp_root, rel, "Earth nav data", "apt.dat")
        if not os.path.isfile(apt):
            continue
        n, lg = parse_apt_dat(apt, airports)
        total_rows += n
        legacy += lg

    os.makedirs(os.path.dirname(out), exist_ok=True)
    lines = []
    rwy_count = 0
    for icao, ap in sorted(airports.items()):
        nm = (ap["name"] or "").replace("|", "/")
        for r in ap["runways"]:
            aid, alat, alon, aelev = r["a"]
            bid, blat, blon, belev = r["b"]
            ln = haversine_m(alat, alon, blat, blon)
            if ln < 30 or ln > 12000:
                continue
            try:
                w = float(r["width"])
            except ValueError:
                w = 30.0
            if w < 3 or w > 200:
                w = 30.0
            try:
                e1 = int(float(aelev))
            except ValueError:
                e1 = 0
            lines.append("%s|%s|%s|%.6f|%.6f|%s|%.6f|%.6f|%d|%d|%d|%s" % (
                icao, nm, aid, alat, alon, bid, blat, blon,
                round(ln), round(w), e1, r["surf"]))
            rwy_count += 1

    with io.open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("# LandingReport RunwayIndex v1 %d\n" % len(lines))
        f.write("\n".join(lines))

    print("airports: %d" % len(airports))
    print("runway rows parsed: %d (legacy rows skipped: %d)" % (total_rows, legacy))
    print("runways written: %d" % rwy_count)
    print("output: %s (%.2f MB)" % (out, os.path.getsize(out) / 1048576.0))

    # 自检：打印 ZSNJ
    with io.open(out, "r", encoding="utf-8") as f:
        for line in f:
            if line.startswith("ZSNJ|"):
                print("check:", line.strip())


if __name__ == "__main__":
    main()
