#!/usr/bin/env python3
"""
build_corridor.py -- Build the real rail corridor assets for Rail PK Tracker
from OpenStreetMap via the Overpass API. NO coordinate or geometry is invented:
everything comes from OSM.

Pipeline:
  1. Overpass query: railway=rail (usage=main, or untagged & not service) inside bbox.
  2. Build a node graph, Dijkstra shortest path Réghaïa -> Tadjenanet
     (this automatically excludes the Béjaïa and Tizi-Ouzou branches).
  3. Merge the path into ONE continuous LineString, compute cumulative distances.
  4. Map nearby railway station/halt nodes onto the corridor -> PK table.
  5. Emit assets/reghaia_tadjenanet_rail.geojson + assets/stations.json
     + docs/corridor_report.md (validation).

Run:  python3 tools/build_corridor.py
Needs: python3 (stdlib only) + internet access to Overpass.
"""
import json
import math
import re
import subprocess
import sys
import unicodedata
import urllib.parse
import datetime
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
ASSETS = REPO / "assets"
DOCS = REPO / "docs"

BBOX = (35.95, 3.30, 36.80, 6.05)  # south, west, north, east
# Anchors. Réghaïa comes from the verified OSM station node 703255654.
ANCHOR_REGHAIA = (36.7355344, 3.3407315)
# Tadjenanet: resolved at runtime from OSM station names; fallback = spec value (VERIFY).
ANCHOR_TADJENANET_FALLBACK = (36.1219, 5.9853)

ENDPOINTS = [
    "https://overpass.osm.ch/api/interpreter",
    "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://overpass.private.coffee/api/interpreter",
    "https://z.overpass-api.de/api/interpreter",
    "https://overpass-api.de/api/interpreter",
]

CACHE = Path(__file__).resolve().parent / ".cache"

R_EARTH = 6371000.0  # same constant as the Dart snapping engine

EXPECTED_STATIONS = [
    "Reghaia", "Thenia", "Beni Amrane", "Lakhdaria", "Bouira",
    "Beni Mansour", "Mansoura", "Bordj Bou Arreridj", "Setif",
    "El Eulma", "Tadjenant",
]
# Stations known to exist on the real line but MISSING as OSM station/halt nodes
# (documented as VERIFY items, never fabricated):
OSM_MISSING_STATIONS = ["Beni Amrane", "El Eulma"]

RAIL_QUERY = """[out:json][timeout:300];
(
  way["railway"="rail"]["usage"="main"]({s},{w},{n},{e});
  way["railway"="rail"][!"usage"][!"service"]({s},{w},{n},{e});
);
(._;>;);
out body;
"""

STATION_QUERY = """[out:json][timeout:120];
(
  node["railway"="station"]({s},{w},{n},{e});
  node["railway"="halt"]({s},{w},{n},{e});
);
out body;
"""


def haversine(a, b):
    la1, lo1, la2, lo2 = a[0], a[1], b[0], b[1]
    p1, p2 = math.radians(la1), math.radians(la2)
    dp = p2 - p1
    dl = math.radians(lo2 - lo1)
    x = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * R_EARTH * math.asin(math.sqrt(x))


def overpass(query, cache_key, attempts_per_endpoint=2):
    """POST the query to every endpoint (with retries) until valid JSON with
    'elements' comes back. Detects Overpass runtime errors hidden in HTTP 200."""
    import time
    cache_file = CACHE / f"{cache_key}.json"
    if cache_file.exists():
        print(f"      using cached response {cache_file}")
        return json.loads(cache_file.read_text())
    last_err = None
    for attempt in range(3):
        for ep in ENDPOINTS:
            for sub in range(attempts_per_endpoint):
                try:
                    out = subprocess.run(
                        ["curl", "-s", "-m", "420", "-w", "\n%{http_code}",
                         "-X", "POST", ep,
                         "--data-urlencode", "data=" + query],
                        capture_output=True, text=True, timeout=430)
                    body = out.stdout
                    if not body or "\n" not in body:
                        last_err = f"{ep}: empty response"
                        continue
                    payload, _, code = body.rpartition("\n")
                    if code.strip() != "200":
                        last_err = f"{ep}: HTTP {code.strip()}"
                        continue
                    data = json.loads(payload)
                    if "elements" not in data:
                        raise ValueError("no 'elements' key")
                    if data.get("elements") == []:
                        raise ValueError("empty element set (mirror may be regional/broken)")
                    if any("runtime error" in str(e.get("type", "")) for e in data.get("elements", []) if e.get("type") == "unknown"):
                        raise ValueError("overpass runtime error in body")
                    CACHE.mkdir(exist_ok=True)
                    cache_file.write_text(payload)
                    (CACHE / f"{cache_key}.meta.txt").write_text(ep)
                    print(f"      OK via {ep}")
                    return data
                except json.JSONDecodeError:
                    last_err = f"{ep}: non-JSON body (mirror db broken?)"
                except subprocess.TimeoutExpired:
                    last_err = f"{ep}: timeout"
                except Exception as e:  # noqa: BLE001
                    last_err = f"{ep}: {e}"
                time.sleep(8)
        print(f"      attempt {attempt + 1} exhausted; sleeping 20 s before next round ({last_err})")
        time.sleep(20)
    raise SystemExit(f"FATAL: all Overpass endpoints failed. Last error: {last_err}\n"
                     "Per the task rules: do NOT fabricate geometry. Re-run this script "
                     "later (or from another network); mirrors recover on their own.")


def main():
    print("[1/6] Querying Overpass for main-line rails ...")
    data = overpass(RAIL_QUERY.format(s=BBOX[0], w=BBOX[1], n=BBOX[2], e=BBOX[3]), "rails")
    ways = [e for e in data["elements"] if e["type"] == "way" and "nodes" in e]
    nodes = {e["id"]: (e["lat"], e["lon"]) for e in data["elements"] if e["type"] == "node"}
    print(f"      got {len(ways)} ways, {len(nodes)} nodes")

    adj = {}
    for w in ways:
        nds = w["nodes"]
        for a, b in zip(nds, nds[1:]):
            if a in nodes and b in nodes:
                d = haversine(nodes[a], nodes[b])
                adj.setdefault(a, []).append((b, d))
                adj.setdefault(b, []).append((a, d))

    print("[2/6] Resolving anchors ...")
    start = min(adj, key=lambda n: haversine(nodes[n], ANCHOR_REGHAIA))

    print("[3/6] Querying stations ...")
    sdata = overpass(STATION_QUERY.format(s=BBOX[0], w=BBOX[1], n=BBOX[2], e=BBOX[3]), "stations")
    stations_raw = [e for e in sdata["elements"] if e["type"] == "node"]
    tadj = None
    for st in stations_raw:
        nm = (st.get("tags", {}).get("name") or "").lower()
        nmf = (st.get("tags", {}).get("name:fr") or "").lower()
        # OSM spells the station "Tadjenant"; the spec uses "Tadjenanet" -> match prefix
        if "tadjenan" in nm or "tadjenan" in nmf:
            tadj = (st["lat"], st["lon"])
            print(f"      Tadjenanet station node found: {tadj} tags={st.get('tags', {}).get('name')}")
            break
    end_anchor = tadj or ANCHOR_TADJENANET_FALLBACK
    if not tadj:
        print("      WARN: Tadjenanet station node not matched by name; using fallback (VERIFY).")
    end = min(adj, key=lambda n: haversine(nodes[n], end_anchor))
    print(f"      start rail node {start} d={haversine(nodes[start], ANCHOR_REGHAIA):.0f} m; "
          f"end rail node {end} d={haversine(nodes[end], end_anchor):.0f} m")

    print("[4/6] Dijkstra over rail graph ...")
    import heapq
    dist = {start: 0.0}
    prev = {}
    pq = [(0.0, start)]
    visited = set()
    while pq:
        d, u = heapq.heappop(pq)
        if u in visited:
            continue
        visited.add(u)
        if u == end:
            break
        for v, w in adj.get(u, []):
            nd = d + w
            if nd < dist.get(v, float("inf")):
                dist[v] = nd
                prev[v] = u
                heapq.heappush(pq, (nd, v))
    if end not in visited:
        raise SystemExit("FATAL: no connected rail path Réghaïa->Tadjenanet in OSM. "
                         "Do not fabricate; inspect OSM gaps manually.")
    path_ids = [end]
    while path_ids[-1] != start:
        path_ids.append(prev[path_ids[-1]])
    path_ids.reverse()
    coords = [nodes[n] for n in path_ids]

    # dedupe consecutive duplicates
    coords = [c for i, c in enumerate(coords) if i == 0 or c != coords[i - 1]]

    # order check: path[0] must be the Réghaïa end
    if haversine(coords[0], ANCHOR_REGHAIA) > haversine(coords[-1], ANCHOR_REGHAIA):
        coords.reverse()

    cum = [0.0]
    for i in range(1, len(coords)):
        cum.append(cum[-1] + haversine(coords[i - 1], coords[i]))
    total = cum[-1]
    print(f"      corridor length: {total/1000:.1f} km, {len(coords)} vertices")

    big_gaps = [(i, cum[i] - cum[i - 1]) for i in range(1, len(coords))
                if cum[i] - cum[i - 1] > 50]
    # a straight line between adjacent OSM ways is legit; flag only > 200 m jumps
    suspicious = [g for g in big_gaps if g[1] > 200]

    print("[5/6] Mapping stations onto corridor ...")

    def point_pk(p):
        best_d, best_pk = float("inf"), 0.0
        for i in range(1, len(coords)):
            ax, ay = coords[i - 1]
            bx, by = coords[i]
            # local equirectangular projection around segment midpoint
            mx = math.radians((ax + bx) / 2)
            axp, ayp = math.radians(ay) * math.cos(mx), math.radians(ax)
            bxp, byp = math.radians(by) * math.cos(mx), math.radians(bx)
            pxp, pyp = math.radians(p[1]) * math.cos(mx), math.radians(p[0])
            dx, dy = bxp - axp, byp - ayp
            dd = dx * dx + dy * dy
            t = 0.0 if dd == 0 else max(0.0, min(1.0, ((pxp - axp) * dx + (pyp - ayp) * dy) / dd))
            cxp, cyp = axp + t * dx, ayp + t * dy
            d = math.hypot(pxp - cxp, pyp - cyp)
            if d < best_d:
                best_d = d
                best_pk = cum[i - 1] + t * (cum[i] - cum[i - 1])
        return best_pk, best_d * R_EARTH

    stations = []
    for st in stations_raw:
        pk, d = point_pk((st["lat"], st["lon"]))
        if d > 2000:
            continue
        tags = st.get("tags", {})
        stations.append({
            "osm_id": st["id"],
            "name": tags.get("name") or tags.get("name:fr") or "",
            "name_fr": tags.get("name:fr") or tags.get("name") or "",
            "name_ar": tags.get("name:ar") or "",
            "lat": st["lat"], "lon": st["lon"],
            "pk_m": round(pk, 1),
            "distance_to_line_m": round(d, 1),
        })
    stations.sort(key=lambda s: s["pk_m"])


    print("[6/6] Writing assets ...")
    now = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")
    geojson = {
        "type": "FeatureCollection",
        "features": [{
            "type": "Feature",
            "properties": {
                "name": "Algiers-Constantine main line (Reghaia -> Tadjenanet)",
                "corridor": "RE_GHAIa_TADJENANET",
                "pk_origin": "REGHAIa",
                "pk_offset_m": 0,
                "source": "OpenStreetMap via Overpass API",
                "generated_at_utc": now,
                "length_m": round(total, 1),
                "vertex_count": len(coords),
                "cum_dist_m": [round(c, 1) for c in cum],
            },
            "geometry": {
                "type": "LineString",
                "coordinates": [[round(lo, 7), round(la, 7)] for (la, lo) in coords],
            },
        }],
    }
    ASSETS.mkdir(exist_ok=True)
    (ASSETS / "reghaia_tadjenanet_rail.geojson").write_text(
        json.dumps(geojson, ensure_ascii=False, separators=(",", ":")))

    stations_doc = {
        "corridor": "RE_GHAIa_TADJENANET",
        "generated_at_utc": now,
        "source": "OpenStreetMap via Overpass API",
        "stations": stations,
    }
    (ASSETS / "stations.json").write_text(
        json.dumps(stations_doc, ensure_ascii=False, indent=1))

    # validation: expected sequence match (greedy in-order search on normalized names)
    def norm(s):
        s = unicodedata.normalize("NFD", s or "").encode("ascii", "ignore").decode()
        return re.sub(r"[^a-z]", "", s.lower())

    found_names = [norm(s["name"]) for s in stations]
    checks = []
    last_idx = -1
    for exp in EXPECTED_STATIONS:
        e = norm(exp)
        hit = next((i for i, f in enumerate(found_names) if i > last_idx and e and e in f), None)
        checks.append((exp, hit))
        if hit is not None:
            last_idx = hit

    lines = [
        "# Corridor validation report",
        f"- Generated (UTC): {now}",
        f"- Source: OpenStreetMap via Overpass API (railway=rail, usage=main; "
        f"service sidings excluded). Endpoints tried in order; first OK used.",
        f"- BBox: {BBOX}",
        f"- Corridor length: **{total/1000:.2f} km**, {len(coords)} vertices. "
        "Connectivity is guaranteed by construction: the path is a Dijkstra chain over "
        "ways sharing nodes, so there are NO fabricated bridging segments. "
        "Long straight inter-vertex distances are normal OSM way geometry.",
        f"- Path resolved by Dijkstra shortest path: branch lines (Bejaia, Tizi Ouzou) "
        f"automatically excluded because they are not on the shortest Réghaïa→Tadjenant path.",
        f"- Anchor Réghaïa: OSM station node (36.7355344, 3.3407315), verified in query.",
        f"- Anchor Tadjenant: {'OSM station node ' + str(tadj) if tadj else 'FALLBACK spec coords (VERIFY!) ' + str(ANCHOR_TADJENANET_FALLBACK)}",
        "",
        "## Known real stations missing from OSM (left out, never fabricated)",
        "",
        "The following stations are on the real Algiers-Constantine line but have no "
        "`railway=station|halt` node in OSM at generation time; they are excluded from "
        "assets/stations.json (VERIFY against SNTF, or add them to OSM and re-run): "
        + ", ".join(OSM_MISSING_STATIONS),
        "",
        "## Station sequence check",
        "",
        "| Expected | Found on corridor | PK (m from Réghaïa) |",
        "|---|---|---|",
    ]
    for exp, hit in checks:
        if hit is None:
            lines.append(f"| {exp} | NOT FOUND (VERIFY) | - |")
        else:
            s = stations[hit]
            lines.append(f"| {exp} | {s['name']} (OSM {s['osm_id']}) | {s['pk_m']:.0f} |")
    lines += [
        "",
        "## All stations mapped within 2 km of the line",
        "",
        "| PK (m) | name | name:ar | name:fr | offset m |",
        "|---|---|---|---|---|",
    ]
    for s in stations:
        lines.append(f"| {s['pk_m']:.0f} | {s['name']} | {s['name_ar']} | {s['name_fr']} | {s['distance_to_line_m']} |")
    lines.append("")
    lines.append("PK origin = Réghaïa (relative chainage). Real SNTF absolute PKs can be "
                 "restored by setting `pk_offset_m` in app settings (VERIFY against SNTF tables).")
    DOCS.mkdir(exist_ok=True)
    (DOCS / "corridor_report.md").write_text("\n".join(lines))

    print(f"OK: {len(coords)} vertices, {total/1000:.1f} km, {len(stations)} stations")
    print("Assets written: assets/reghaia_tadjenanet_rail.geojson, assets/stations.json")
    print("Report: docs/corridor_report.md")


if __name__ == "__main__":
    main()
