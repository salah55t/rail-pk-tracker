# Assumptions & VERIFY list

Everything below is either an explicit engineering assumption or an item that
must be verified against official (SNTF) sources or a future OSM survey.
**No coordinate, station or geometry was invented** — all corridor data comes
from OpenStreetMap via `tools/build_corridor.py`.

## Data provenance (verified)

| Item | Value | Source |
|---|---|---|
| Réghaïa anchor | OSM station node `703255654` (36.7355344, 3.3407315) | Overpass query, matched name "Reghaïa" |
| Tadjenant anchor | OSM station node `3900624365` (36.1121609, 5.9844085) | Overpass, name "Tadjenant" (spec spelled it "Tadjenanet") |
| Corridor length | 334 221 m, 3134 vertices | OSM `railway=rail` (`usage=main` or untagged & not service), bbox 35.95,3.30,36.80,6.05 |
| Branch exclusion | Béjaïa + Tizi-Ouzou branches off-path | Dijkstra shortest path Réghaïa→Tadjenant |
| Stations mapped | 29 station/halt nodes within 2 km of the line | Overpass nodes |

## VERIFY items (cannot be resolved offline)

1. **Beni Amrane** and **El Eulma** stations exist on the real line but have NO
   `railway=station|halt` node in OSM (2026-12 survey). They are therefore
   absent from `assets/stations.json`. Fix by mapping them in OSM and re-running
   `tools/build_corridor.py` — the app UI will pick them up automatically.
2. **Absolute SNTF chainage**: the real PK origin of the Algiers–Constantine
   line is unknown to this project. The app uses relative PK from Réghaïa and
   exposes `pk_offset_m` in Settings. VERIFY against SNTF tables (e.g. if
   Réghaïa ≈ PK 27+xxx, set offset ≈ 27000).
3. **Station naming**: OSM names may differ from SNTF official names
   ("Mansourah" vs "Mansoura", "Tadjenant" vs "Tadjenanet").
4. **Battery acceptance (<12%/h over 8 h)** cannot be verified in CI — requires
   an on-device test. The foreground service uses 1 Hz sampling and 15 s
   notification updates, which is the conservative end.
5. **A1 highway parallel stretch**: the bearing guard uses a 3-fix smoothed
   heading; validated by replay, but real A1 geometry near Réghaïa should be
   checked with a road-drive test (VERIFY).
6. **OSM completeness of `usage=main`** on the Algerian network: the pipeline
   also accepts untagged, non-service rails, so gaps are unlikely, but a
   future OSM change may require re-running the pipeline.

## Engineering assumptions

1. **Earth radius 6 371 000 m** used consistently in Python (pipeline) and Dart
   (engine) so cumulative distances match bit-for-bit.
2. **PK error ≤ 30 m @ accuracy ≤ 10 m** holds when GPS noise is bounded by
   ~1.5 × accuracy (same relation as the snap threshold). A noise of ±20 m per
   axis inherently produces ~±30 m of chainage scatter on any correct
   map-matcher — the replay suite therefore tests the 30 m bound at accuracy
   8 m (noise ±12 m) and a bounded-error scenario at accuracy 20 m.
3. **Firebase sync is optional**: `assets/firebase_config.json` ships with
   placeholders → LOCAL-ONLY mode (tracking, snapping, outbox, UI all work;
   nothing is broadcast). Anonymous auth + RTDB REST are used (no
   google-services.json, no Firebase Gradle plugins) so the APK builds without
   a Firebase project. Security rules template in `docs/firebase_rules.json`
   must be hardened for production.
4. **Release APK is signed with the debug keystore** (Flutter template
   default) — installable for field testing, not for Play Store. Add a real
   keystore + `key.properties` before publishing.
5. **Tile caching** is a custom file cache (`lib/ui/caching_tile_provider.dart`):
   visited tiles persist offline; unvisited areas show the vector corridor +
   stations on a blank background. (`flutter_map_tile_caching` was avoided to
   keep the CI build dependency-light; swap-in is a future task.)
6. **Double-track sections**: the Dijkstra path follows one strand; the ±80 m
   snap threshold comfortably covers the parallel strand (~4 m gauge-centre
   separation).
7. **Android 14+ FGS**: service declared with `foregroundServiceType="location"`;
   POST_NOTIFICATIONS is declared but not runtime-requested (Android 13+ drops
   the notification silently if not granted — tracking still works). Add a
   runtime request before production.
8. **Broadcast seq** is per-process monotonic; restored from `last_seq` pref
   after service restarts. Idempotency on the receiver is by
   `(device_id, seq)` RTDB path.

## Overpass endpoints

Primary: `overpass.osm.ch`, fallbacks: `maps.mail.ru`, `kumi.systems`,
`private.coffee`, `z.overpass-api.de`, `overpass-api.de`. The script retries
with backoff and caches successful responses in `tools/.cache/`.
