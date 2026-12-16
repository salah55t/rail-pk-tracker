/// User-defined reference points (v1.3.8 "pro map"): named pins dropped by a
/// LONG-PRESS anywhere on the map — on the rail, beside it or kilometres
/// away (villages, level crossings, depots, meeting spots...).
///
/// Persistence: SharedPreferences as a JSON list (`ref_points_v1`), fully
/// offline. The service is a ChangeNotifier so the map canvas and the
/// management sheet rebuild live on add/remove.
///
/// Rendering + interaction live in zoomable_corridor.dart / corridor_painter
/// (map-pin style marker with an upright label, OSM/Mapbox practice).
library;

import 'dart:async';

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'geo_utils.dart';

/// One saved reference point.
class RefPoint {
  final String id;
  final String name;
  final double lat;
  final double lon;
  final int createdAtMs;

  const RefPoint({
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    required this.createdAtMs,
  });

  factory RefPoint.fromJson(Map<String, dynamic> j) => RefPoint(
        id: (j['id'] ?? '') as String,
        name: (j['name'] ?? '') as String,
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        createdAtMs: (j['created'] as num?)?.toInt() ?? 0,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'lat': lat,
        'lon': lon,
        'created': createdAtMs,
      };

  /// Great-circle distance to another coordinate in meters (haversine,
  /// R = 6371000 — same constant as tools/build_corridor.py).
  double distanceToM(double lat, double lon) =>
      haversineM(this.lat, this.lon, lat, lon);
}

class WaypointService extends ChangeNotifier {
  static const _prefsKey = 'ref_points_v1';
  static const maxPoints = 100;

  final List<RefPoint> _points = [];
  bool _loaded = false;

  List<RefPoint> get points => List.unmodifiable(_points);

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw) as List;
      _points
        ..clear()
        ..addAll(list
            .whereType<Map>()
            .map((e) => RefPoint.fromJson(e.cast<String, dynamic>()))
            .where((p) => p.id.isNotEmpty));
      _points.sort((a, b) => a.createdAtMs.compareTo(b.createdAtMs));
      notifyListeners();
    } catch (e) {
      debugPrint('WAYPOINTS load failed: $e');
    }
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey,
          jsonEncode(_points.map((p) => p.toJson()).toList()));
    } catch (e) {
      debugPrint('WAYPOINTS save failed: $e');
    }
  }

  /// Adds a point (newest last). Returns the created point, or null when the
  /// storage is full.
  RefPoint? add(String name, double lat, double lon) {
    if (_points.length >= maxPoints) return null;
    final p = RefPoint(
      id: 'wp_${DateTime.now().millisecondsSinceEpoch}',
      name: name.trim().isEmpty ? 'PK' : name.trim(),
      lat: lat,
      lon: lon,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _points.add(p);
    notifyListeners();
    unawaited(_save());
    return p;
  }

  void remove(String id) {
    _points.removeWhere((p) => p.id == id);
    notifyListeners();
    unawaited(_save());
  }

  void clear() {
    _points.clear();
    notifyListeners();
    unawaited(_save());
  }
}
