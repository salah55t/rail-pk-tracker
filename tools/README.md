# tools/

## build_corridor.py — OSM corridor pipeline (the only source of geometry)

```bash
python3 tools/build_corridor.py
```

- Queries Overpass (with mirror fallback + retry + local cache) for
  `railway=rail` (`usage=main`, or untagged & not service) inside
  bbox `35.95,3.30,36.80,6.05`.
- Resolves the anchors from OSM station nodes (Réghaïa `703255654`,
  Tadjenant `3900624365`) and walks the graph with Dijkstra — the Béjaïa and
  Tizi-Ouzou branches drop out automatically (not on the shortest path).
- Emits `assets/reghaia_tadjenanet_rail.geojson` (with `cum_dist_m`),
  `assets/stations.json`, and the validation report
  `docs/corridor_report.md`.
- Requires only Python 3 stdlib + network access to Overpass.

If Overpass is unreachable the script **fails without fabricating anything** —
retry later or from another network; mirrors recover on their own.

## gpx_to_fixes.py — GPX replay helper

Converts a real GPX track (`<trkpt lat lon><time>`) into the JSON fixes format
consumed by the replay tests:

```bash
python3 tools/gpx_to_fixes.py track.gpx > fixes.json
# each entry: {"ts": ms, "lat": .., "lon": .., "accuracy_m": 8, "speed_ms": ..}
```

Useful to replay a field recording through the same acceptance checks as
`test/replay_test.dart`.
