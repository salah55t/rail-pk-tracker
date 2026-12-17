/// GPS track recorder (v1.4.5): records the RAW GPS position while the user
/// moves — on the rail or anywhere outside it — and saves the trip as a
/// named track that is drawn over the map. Typical use: start recording when
/// the train leaves, stop it on arrival; the recorded polyline then maps the
/// streets/areas the train really went through, which is how the offline map
/// gets filled in by hand.
///
/// Persistence: one JSON file in the app documents folder
/// (`saved_tracks.json`), written atomically (temp file + rename) so a dead
/// battery can never leave a half-written file. Points are stored compactly
/// as `[lat, lon, ts, acc]` rows and filtered while recording (a new point
/// only when the position moved >= 4 m or 15 s passed), which keeps a
/// multi-hour trip in the tens of kilobytes instead of megabytes.
///
/// Robustness: the in-progress track is flushed to disk every 12 points, so
/// an app kill mid-trip still leaves a usable track behind (it is restored as
/// a normal saved track on the next launch).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'geo_utils.dart';

/// One recorded fix.
class TrackPoint {
  final double lat;
  final double lon;
  final int tsMs;
  final double accM;

  const TrackPoint({
    required this.lat,
    required this.lon,
    required this.tsMs,
    this.accM = 0,
  });

  /// Compact row `[lat, lon, ts, acc]` (JSON array, no keys — small file).
  List<double> toJson() => [lat, lon, tsMs.toDouble(), accM];

  factory TrackPoint.fromJson(List<dynamic> j) => TrackPoint(
        lat: (j[0] as num).toDouble(),
        lon: (j[1] as num).toDouble(),
        tsMs: (j[2] as num).toInt(),
        accM: j.length > 3 ? (j[3] as num).toDouble() : 0,
      );
}

/// A finished (or in-progress) trip.
class SavedTrack {
  final String id;
  String name;
  final int startedAtMs;
  int endedAtMs;
  final int colorIndex;
  bool visible;
  final List<TrackPoint> points;

  double? _distM;
  MapTrack? _mapTrack;

  SavedTrack({
    required this.id,
    required this.name,
    required this.startedAtMs,
    required this.endedAtMs,
    required this.colorIndex,
    required this.points,
    this.visible = true,
  });

  /// Path length in metres (haversine, cached).
  double get distanceM {
    final cached = _distM;
    if (cached != null) return cached;
    var d = 0.0;
    for (var i = 1; i < points.length; i++) {
      d += haversineM(
          points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon);
    }
    _distM = d;
    return d;
  }

  Duration get duration =>
      Duration(milliseconds: math.max(0, endedAtMs - startedAtMs));

  Map<String, dynamic> toJson({bool live = false}) => {
        'id': id,
        'name': name,
        's': startedAtMs,
        'e': endedAtMs,
        'c': colorIndex,
        'h': !visible,
        'live': live,
        'p': points.map((p) => p.toJson()).toList(),
      };

  factory SavedTrack.fromJson(Map<String, dynamic> j) => SavedTrack(
        id: (j['id'] ?? '') as String,
        name: (j['name'] ?? '') as String,
        startedAtMs: (j['s'] as num?)?.toInt() ?? 0,
        endedAtMs: (j['e'] as num?)?.toInt() ?? 0,
        colorIndex: (j['c'] as num?)?.toInt() ?? 0,
        visible: j['h'] != true,
        points: ((j['p'] as List?) ?? const [])
            .whereType<List<dynamic>>()
            .map(TrackPoint.fromJson)
            .toList(),
      );

  /// Painter-ready polyline, built once per track (the painter projects the
  /// lat/lon pairs itself, so no per-frame allocation while panning).
  MapTrack get mapTrack => _mapTrack ??= MapTrack(
        id: id,
        color: TrackRecorderService.colorOf(colorIndex),
        points: [for (final p in points) [p.lat, p.lon]],
      );
}

/// One polyline the map painter draws (kept free of any service state so the
/// painter stays a pure renderer).
class MapTrack {
  final String id;
  final List<List<double>> points; // [lat, lon]
  final Color color;
  final bool active;
  const MapTrack({
    required this.id,
    required this.points,
    required this.color,
    this.active = false,
  });
}

class TrackRecorderService extends ChangeNotifier {
  static const _fileName = 'saved_tracks.json';
  static const maxTracks = 40;

  /// A track needs at least this many points to be worth saving.
  static const minPoints = 4;

  /// Minimum movement (m) or time (ms) between two recorded points: kills
  /// GPS jitter while standing still without losing slow turns.
  static const _minStepM = 4.0;
  static const _minStepMs = 15000;

  /// Track colours, distinct from the rail green and the pin amber.
  static const palette = <Color>[
    Color(0xFF00E5FF), // cyan
    Color(0xFFFFC107), // amber
    Color(0xFFE040FB), // purple
    Color(0xFF69F0AE), // mint
    Color(0xFFFF8A65), // coral
    Color(0xFF40C4FF), // light blue
    Color(0xFFFFEB3B), // yellow
    Color(0xFFF48FB1), // pink
  ];

  static Color colorOf(int index) =>
      palette[index % palette.length];

  final List<SavedTrack> _tracks = [];
  final List<TrackPoint> _live = [];
  bool _recording = false;
  bool _loaded = false;
  int _startedAtMs = 0;
  double _liveDistM = 0;

  bool get isRecording => _recording;
  int get startedAtMs => _startedAtMs;

  /// Points of the track being recorded right now (read-only use).
  List<TrackPoint> get livePoints => _live;
  double get liveDistanceM => _liveDistM;
  int get liveCount => _live.length;

  /// Saved tracks, newest first (read-only use).
  List<SavedTrack> get tracks => _tracks;

  /// Polylines to draw: every visible saved track + the live one on top.
  List<MapTrack> get mapTracks => [
        for (final t in _tracks)
          if (t.visible && t.points.length >= 2) t.mapTrack,
        if (_recording && _live.length >= 2)
          MapTrack(
            id: 'live',
            color: const Color(0xFFFF1744),
            active: true,
            points: [for (final p in _live) [p.lat, p.lon]],
          ),
      ];

  // ------------------------------------------------------------------
  // Recording
  // ------------------------------------------------------------------

  /// Starts a new recording (clears any previous live points).
  void start() {
    if (_recording) return;
    _recording = true;
    _startedAtMs = DateTime.now().millisecondsSinceEpoch;
    _live.clear();
    _liveDistM = 0;
    notifyListeners();
  }

  /// Feeds one GPS fix. Call this for every state update of the tracking
  /// engine; the service filters jitter and ignores everything while not
  /// recording.
  void addFix(double lat, double lon, double accM, int tsMs) {
    if (!_recording) return;
    if (lat == 0 || lon == 0 || !lat.isFinite || !lon.isFinite) return;
    if (_live.isNotEmpty) {
      final last = _live.last;
      final d = haversineM(last.lat, last.lon, lat, lon);
      final dt = (tsMs - last.tsMs).abs();
      if (d < _minStepM && dt < _minStepMs) return;
      _liveDistM += d;
    }
    _live.add(TrackPoint(lat: lat, lon: lon, tsMs: tsMs, accM: accM));
    // Periodic flush: an app kill mid-trip must not lose the whole track.
    if (_live.length % 12 == 0) unawaited(_save());
    notifyListeners();
  }

  /// Stops the recording and stores it. Returns the saved track, or null
  /// when the trip was too short to be worth keeping (< [minPoints] fixes).
  Future<SavedTrack?> stop() async {
    if (!_recording) return null;
    _recording = false;
    if (_live.length < minPoints) {
      _live.clear();
      _liveDistM = 0;
      notifyListeners();
      return null;
    }
    final t = SavedTrack(
      id: 'tr_${_startedAtMs}',
      name: '',
      startedAtMs: _startedAtMs,
      endedAtMs: _live.last.tsMs,
      colorIndex: _nextColor(),
      points: List.of(_live),
    );
    _tracks.insert(0, t);
    if (_tracks.length > maxTracks) {
      _tracks.removeRange(maxTracks, _tracks.length);
    }
    _live.clear();
    _liveDistM = 0;
    await _save();
    notifyListeners();
    return t;
  }

  /// Abandons the in-progress track without saving anything.
  void discard() {
    if (!_recording && _live.isEmpty) return;
    _recording = false;
    _live.clear();
    _liveDistM = 0;
    notifyListeners();
    unawaited(_save());
  }

  int _nextColor() {
    var best = 0;
    var bestCount = 1 << 30;
    for (var c = 0; c < palette.length; c++) {
      var n = 0;
      for (final t in _tracks) {
        if (t.colorIndex == c) n++;
      }
      if (n < bestCount) {
        bestCount = n;
        best = c;
      }
    }
    return best;
  }

  // ------------------------------------------------------------------
  // Saved-track management
  // ------------------------------------------------------------------

  Future<void> rename(String id, String name) async {
    final t = _findById(id);
    if (t == null) return;
    t.name = name.trim();
    await _save();
    notifyListeners();
  }

  Future<void> setVisible(String id, bool visible) async {
    final t = _findById(id);
    if (t == null) return;
    t.visible = visible;
    await _save();
    notifyListeners();
  }

  Future<void> delete(String id) async {
    final n = _tracks.length;
    _tracks.removeWhere((t) => t.id == id);
    if (_tracks.length == n) return;
    await _save();
    notifyListeners();
  }

  Future<void> clearAll() async {
    _tracks.clear();
    await _save();
    notifyListeners();
  }

  SavedTrack? _findById(String id) {
    for (final t in _tracks) {
      if (t.id == id) return t;
    }
    return null;
  }

  // ------------------------------------------------------------------
  // Persistence
  // ------------------------------------------------------------------

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final f = await _file();
      if (!f.existsSync()) return;
      final j = jsonDecode(await f.readAsString());
      final list = (j['tracks'] as List?) ?? const [];
      for (final e in list.whereType<Map>()) {
        try {
          final t = SavedTrack.fromJson(e.cast<String, dynamic>());
          // A `live` entry is a trip that was interrupted by an app kill —
          // it comes back as a normal (visible) track instead of vanishing.
          if (t.points.length >= 2) _tracks.add(t);
        } catch (_) {
          // one broken row must not lose the whole file
        }
      }
      _tracks.sort((a, b) => b.startedAtMs.compareTo(a.startedAtMs));
      if (_tracks.isNotEmpty) notifyListeners();
    } catch (e) {
      debugPrint('TRACKS load failed: $e');
    }
  }

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}${Platform.pathSeparator}$_fileName');
  }

  Future<void> _save() async {
    try {
      final rows = <Map<String, dynamic>>[
        for (final t in _tracks) t.toJson(),
      ];
      // Keep the in-progress trip on disk too, so it survives an app kill.
      if (_recording && _live.length >= 2) {
        rows.add(SavedTrack(
          id: 'live',
          name: '',
          startedAtMs: _startedAtMs,
          endedAtMs: _live.last.tsMs,
          colorIndex: 0,
          points: List.of(_live),
        ).toJson(live: true));
      }
      final f = await _file();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode({'v': 1, 'tracks': rows}),
          flush: true);
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('TRACKS save failed: $e');
    }
  }
}
