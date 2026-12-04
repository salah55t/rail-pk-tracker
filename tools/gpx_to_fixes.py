#!/usr/bin/env python3
"""Convert a GPX track to the JSON fixes format used by the replay tests.

Usage:
    python3 tools/gpx_to_fixes.py track.gpx [--accuracy 8] [--out fixes.json]

Each output entry: {"ts": epoch_ms, "lat": .., "lon": .., "accuracy_m": .., "speed_ms": ..}
Speed is derived from consecutive points when timestamps are present.
"""
import argparse
import json
import math
import sys
import xml.etree.ElementTree as ET
from datetime import datetime, timezone

R = 6371000.0


def haversine(a, b):
    p1, p2 = math.radians(a[0]), math.radians(b[0])
    dp = p2 - p1
    dl = math.radians(b[1] - a[1])
    x = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R * math.asin(math.sqrt(x))


def parse_time(s):
    if not s:
        return None
    s = s.replace("Z", "+00:00")
    try:
        return datetime.fromisoformat(s).timestamp() * 1000
    except ValueError:
        return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("gpx")
    ap.add_argument("--accuracy", type=float, default=8.0)
    ap.add_argument("--out", default=None)
    args = ap.parse_args()

    tree = ET.parse(args.gpx)
    pts = []
    for trkpt in tree.getroot().iter("{http://www.topografix.com/GPX/1/1}trkpt",
                                     "{http://www.topografix.com/GPX/1/0}trkpt"):
        lat = float(trkpt.get("lat"))
        lon = float(trkpt.get("lon"))
        t = None
        for child in trkpt:
            if child.tag.endswith("time"):
                t = parse_time(child.text)
        pts.append((t, lat, lon))

    # fallback: synthetic 1 Hz timestamps when GPX lacks <time>
    if pts and pts[0][0] is None:
        base = datetime.now(timezone.utc).timestamp() * 1000
        pts = [(base + i * 1000, la, lo) for i, (t, la, lo) in enumerate(pts)]

    fixes = []
    for i, (t, la, lo) in enumerate(pts):
        speed = 0.0
        if i > 0 and pts[i - 1][0] is not None and t > pts[i - 1][0]:
            dt = (t - pts[i - 1][0]) / 1000.0
            speed = haversine(pts[i - 1][1:3], (la, lo)) / max(dt, 1e-6)
        fixes.append({"ts": int(t), "lat": la, "lon": lo,
                      "accuracy_m": args.accuracy, "speed_ms": round(speed, 2)})

    out = json.dumps(fixes, indent=1)
    if args.out:
        with open(args.out, "w") as f:
            f.write(out)
        print(f"wrote {len(fixes)} fixes -> {args.out}")
    else:
        sys.stdout.write(out)


if __name__ == "__main__":
    main()
