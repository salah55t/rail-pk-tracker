# Rail PK Tracker

Real-time train chainage (PK) tracking on the **Algiers–Constantine main line,
Réghaïa → Tadjenant** corridor. The app snaps 1 Hz GPS fixes onto the OSM rail
corridor **fully offline**, computes the chainage `PK xxx+yyy`, shows it on a
map, and broadcasts it to a paired receiver over Firebase RTDB (with an
offline outbox when there is no network).

> **Arabic / العربية** — تطبيق أندرويد لتتبع موقع القطار على خط الجزائر–قسنطينة
> (الرغاية ← تاجنانت) وحساب عمود الكيلومتر (PK) دون الحاجة إلى الإنترنت.
> التفاصيل أدناه.

---

## How the PK works (bilingual note / ملاحظة)

- **PK 0+000 = Réghaïa station** (OSM node `703255654`, verified 36.7355344, 3.3407315).
  The chainage is *relative*; to display the absolute SNTF chainage set
  **PK offset** in Settings (e.g. `27000` if Réghaïa is PK 27 of the real line — VERIFY).
  / **عمود الكيلومتر يبدأ من محطة الرغاية**؛ لعرض العمود المطلق لشركة SNTF أدخل
  "إزاحة PK" في الإعدادات (قيمة للتحقق).
- Corridor data is **100% OpenStreetMap** (Overpass API), merged into a single
  334.2 km polyline; see `docs/corridor_report.md` for the validation report.
- فروع بجاية وتيزي وزو مستثناة تلقائياً (أقصر مسار بين الرغاية وتاجنانت).

## Features

- 1 Hz GPS sampling in a **foreground service** (keeps running with the screen off)
- Offline map matching: ±2 km search window, adaptive snap threshold
  `max(35 m, 1.5 × accuracy)` capped at 80 m, **3-strike hysteresis** before
  OFF_TRACK, **anti-jump** rejection, smoothed **bearing guard** (protects the
  A1 parallel-road stretch), **dead reckoning ≤ 120 s** in tunnels (ESTIMATED)
- Fixes with accuracy > 50 m are rejected (LOW_ACCURACY)
- Broadcast interval 1 / 2 / 5 / 10 min, payload schema v1 (see
  `lib/models/payload.dart`)
- 8-character pairing code (12 h TTL, max 5 failed joins per minute)
- Offline outbox (Hive, cap 2000, idempotent by `device_id + seq`)
- Map: OSM tiles with a **file cache** (offline-friendly), OpenStreetMap rail
  polyline, station labels (fr/ar), train + raw-GPS markers
- UI languages: **العربية (RTL) / Français / English**

## Build

CI (GitHub Actions) builds the release APK on every push to `main`:
artifact `rail-pk-tracker-apk`. Locally:

```bash
flutter pub get
flutter test          # 42 tests incl. real-corridor GPX replay
flutter build apk --release
# -> build/app/outputs/flutter-apk/app-release.apk
```

## Permissions walkthrough (first launch)

1. Location **while in use** → 2. dialog → location **all the time** (background) →
3. notifications (Android 13+). Disable battery optimization for reliable
   8 h tracking (Android may still throttle; see docs/ASSUMPTIONS.md).

## Pairing (broadcast / watch)

1. Sender: **Pairing → Generate code** → 8 chars, valid 12 h.
2. Receiver: enter the code → **Watch** → live map of the remote train.
3. Requires Firebase keys in `assets/firebase_config.json`; without them the
   app runs in **LOCAL-ONLY** mode (tracking + outbox still work).
   Security rules template: `docs/firebase_rules.json`.

## Regenerate the corridor from OSM

```bash
python3 tools/build_corridor.py     # stdlib only; hits Overpass mirrors
```

Writes `assets/reghaia_tadjenanet_rail.geojson`, `assets/stations.json` and
`docs/corridor_report.md`. Do **not** hand-edit the assets: real geometry comes
only from OSM (no fabricated coordinates). The script caches Overpass responses
in `tools/.cache/` (git-ignored).

## Repository layout

```
lib/services/snapper.dart        # PK/map-matching engine (pure Dart, unit-tested)
lib/models/corridor.dart         # OSM corridor + stations, windowed projection
lib/services/tracking_controller.dart  # tracking pipeline (1 Hz -> snap -> broadcast)
lib/services/sync/               # RTDB REST client + pairing + outbox flush
lib/ui/                          # corridor view (CustomPainter), settings, pairing, watch screens
assets/                          # OSM corridor + stations + firebase config
tools/build_corridor.py          # Overpass pipeline (real data only)
docs/                            # validation report, assumptions, RTDB rules
```

## Assumptions & VERIFY list

See **[docs/ASSUMPTIONS.md](docs/ASSUMPTIONS.md)** — includes the stations
missing from OSM (Beni Amrane, El Eulma), the unknown absolute SNTF PK origin,
and the physics note about the 30 m acceptance bound.
