/// Corridor model: the OSM-derived Réghaïa → Tadjenant main line as ONE
/// continuous polyline plus its cumulative-distance table and the station list.
/// Loading works offline (bundled assets); no network is involved.
library;

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import '../services/geo_utils.dart';

class Station {
  final String name;
  final String nameAr;
  final String nameFr;
  final double lat;
  final double lon;
  final double pkM; // chainage from corridor origin (Réghaïa), meters
  final int osmId;

  const Station({
    required this.name,
    required this.nameAr,
    required this.nameFr,
    required this.lat,
    required this.lon,
    required this.pkM,
    required this.osmId,
  });

  factory Station.fromJson(Map<String, dynamic> j) => Station(
        name: (j['name'] ?? '') as String,
        nameAr: (j['name_ar'] ?? '') as String,
        nameFr: (j['name_fr'] ?? '') as String,
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        pkM: (j['pk_m'] as num).toDouble(),
        osmId: (j['osm_id'] ?? 0) as int,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'name_ar': nameAr,
        'name_fr': nameFr,
        'lat': lat,
        'lon': lon,
        'pk_m': pkM,
        'osm_id': osmId,
      };
}

class CorridorHit {
  final double pkM;
  final double offsetM;
  final int segmentIndex;
  final double segmentBearingDeg;
  const CorridorHit({
    required this.pkM,
    required this.offsetM,
    required this.segmentIndex,
    required this.segmentBearingDeg,
  });
}

class CorridorData {
  final List<List<double>> coords; // [lat, lon] pairs
  final List<double> cumDistM; // cumulative distance from origin, same length
  final List<Station> stations;
  final double lengthM;
  final String generatedAtUtc;
  final String source;

  CorridorData({
    required this.coords,
    required this.cumDistM,
    required this.stations,
    required this.lengthM,
    required this.generatedAtUtc,
    required this.source,
  });

  static Future<CorridorData> loadFromAssets() async {
    final geoRaw = await rootBundle.loadString('assets/reghaia_tadjenanet_rail.geojson');
    final stRaw = await rootBundle.loadString('assets/stations.json');
    final geo = jsonDecode(geoRaw) as Map<String, dynamic>;
    final st = jsonDecode(stRaw) as Map<String, dynamic>;
    final f = (geo['features'] as List).first as Map<String, dynamic>;
    final props = f['properties'] as Map<String, dynamic>;
    final rawCoords = (f['geometry']['coordinates'] as List)
        .map((e) => [(e as List)[1] as double, e[0] as double]) // -> [lat, lon]
        .toList();
    final cum = (props['cum_dist_m'] as List).map((e) => (e as num).toDouble()).toList();
    return build(
      coords: rawCoords,
      cum: cum,
      stations: (st['stations'] as List)
          .map((e) => Station.fromJson(e as Map<String, dynamic>))
          .toList(),
      generatedAtUtc: props['generated_at_utc'] as String? ?? '',
      source: props['source'] as String? ?? 'OpenStreetMap',
    );
  }

  /// Testable factory: validates arrays, sorts stations by PK.
  static CorridorData build({
    required List<List<double>> coords,
    required List<double> cum,
    required List<Station> stations,
    required String generatedAtUtc,
    required String source,
  }) {
    assert(coords.length == cum.length, 'coords/cum mismatch');
    final sorted = [...stations]..sort((a, b) => a.pkM.compareTo(b.pkM));
    return CorridorData(
      coords: coords,
      cumDistM: cum,
      stations: sorted,
      lengthM: cum.isEmpty ? 0 : cum.last,
      generatedAtUtc: generatedAtUtc,
      source: source,
    );
  }

  bool get isReady => coords.length > 1 && lengthM > 0;

  /// Project (lat, lon) onto the corridor. When [fromPkHint] is non-null the
  /// search is restricted to a window around it (offline-friendly, O(1) per
  /// fix after the first). Full scan otherwise.
  CorridorHit nearestPkOnCorridor(double lat, double lon, {double? fromPkHint, double windowM = 2000}) {
    int lo = 0, hi = coords.length - 2;
    if (fromPkHint != null) {
      lo = _indexForPk(fromPkHint - windowM);
      hi = _indexForPk(fromPkHint + windowM);
      if (hi < lo) {
        final t = lo;
        lo = hi;
        hi = t;
      }
    }
    double best = double.infinity;
    double bestPk = 0, bestBearing = 0;
    int bestIdx = lo;
    for (var i = lo; i <= hi; i++) {
      final a = coords[i], b = coords[i + 1];
      final p = projectOnSegment(a[0], a[1], b[0], b[1], lat, lon);
      if (p.offsetM < best) {
        best = p.offsetM;
        final segLen = cumDistM[i + 1] - cumDistM[i];
        bestPk = cumDistM[i] + p.t * segLen;
        bestIdx = i;
        bestBearing = bearingDeg(a[0], a[1], b[0], b[1]);
      }
    }
    return CorridorHit(
      pkM: bestPk.clamp(0.0, lengthM),
      offsetM: best,
      segmentIndex: bestIdx,
      segmentBearingDeg: bestBearing,
    );
  }

  int _indexForPk(double pk) {
    if (pk <= 0) return 0;
    if (pk >= lengthM) return coords.length - 2;
    // binary search over cumDistM
    var low = 0, high = cumDistM.length - 1;
    while (low < high - 1) {
      final mid = (low + high) ~/ 2;
      if (cumDistM[mid] <= pk) {
        low = mid;
      } else {
        high = mid;
      }
    }
    return low;
  }

  /// Position of a chainage as [lat, lon] (used by tests, dead reckoning and
  /// the watch-mode rendering).
  List<double> pkToLatLng(double pk) {
    if (pk <= 0) return coords.first;
    if (pk >= lengthM) return coords.last;
    final i = _indexForPk(pk);
    final segLen = cumDistM[i + 1] - cumDistM[i];
    final t = segLen <= 0 ? 0.0 : (pk - cumDistM[i]) / segLen;
    final a = coords[i], b = coords[i + 1];
    return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
  }

  /// Next station strictly after [pk] (or the last station when past the end).
  Station? nextStationAfter(double pk) {
    for (final s in stations) {
      if (s.pkM > pk + 25) return s;
    }
    return stations.isEmpty ? null : stations.last;
  }

  Station? firstStationBefore(double pk) {
    Station? out;
    for (final s in stations) {
      if (s.pkM > pk - 25) break;
      out = s;
    }
    return out;
  }
}
