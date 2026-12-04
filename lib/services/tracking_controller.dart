/// Tracking engine that runs IN THE MAIN ISOLATE (no background-service
/// plugin, no separate Flutter engine, no watchdog receiver).
///
/// WHY THIS ARCHITECTURE (crash fix): the previous pipeline used
/// flutter_background_service, whose Java side spawns a second Flutter engine
/// guarded by an AlarmManager watchdog that respawns the service every 5 s.
/// Any failure while promoting that service to a location foreground service
/// crashed the whole process; the watchdog then relaunched the crashing
/// service, so the app also died immediately on re-open (crash loop). Dart
/// guards could not prevent that because the failure was native/Java-side.
///
/// The engine now lives in the main isolate and screen-off continuity is
/// provided by geolocator's own location foreground service
/// (`foregroundNotificationConfig`), which creates its notification channel,
/// calls startForeground() inside its own (manifest-merged, location-typed)
/// service and stops it when the position stream is cancelled. Every step is
/// still fully guarded: `start()` returns an error string instead of ever
/// throwing, and one bad fix/tick/broadcast can only degrade that step.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/corridor.dart';
import '../models/payload.dart';
import '../services/outbox_queue.dart';
import '../services/settings_service.dart';
import '../services/snapper.dart';
import '../services/sync/rtdb_client.dart';
import '../services/sync/session_sync_service.dart';
import 'geo_utils.dart';

class TrackingController {
  TrackingController() {
    unawaited(_initPersistedIdentity());
  }

  /// Position/broadcast cadence (default 20 s per product request).
  static const updateIntervalS = 20;

  static const _notifChannelName = 'Rail PK Tracker';

  CorridorData? corridor;
  TrackSnapper? snapper;
  OutboxQueue? outbox;
  SessionSyncService? sync;
  Timer? _tickTimer;
  Timer? _broadcastTimer;
  StreamSubscription<Position>? _fixSub;
  StreamController<Map<String, dynamic>>? _stateCtrl;
  SnapResult? _last;
  int _seq = 0;
  String _deviceId = '';
  AppSettings _settings = const AppSettings();
  SettingsService? _settingsSvc;
  bool _running = false;

  double _lastSpeedKmh = 0;
  (List<double>, int)? _prevRaw;

  bool get isRunning => _running;
  String get deviceId => _deviceId;

  /// Live snap state for the UI (same payload shape as before).
  Stream<Map<String, dynamic>> state() {
    _stateCtrl?.close();
    final ctrl = StreamController<Map<String, dynamic>>.broadcast();
    _stateCtrl = ctrl;
    if (_last != null) {
      scheduleMicrotask(() => ctrl.add(_stateToMap(_last!)));
    }
    return ctrl.stream;
  }

  /// Loads device id + settings early so the UI can show the queue count and
  /// the pairing code even before tracking starts. Never throws.
  Future<void> _initPersistedIdentity() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _deviceId = prefs.getString('device_id') ?? _newDeviceId(prefs);
      final svc = SettingsService();
      await svc.load();
      _settingsSvc = svc;
      _settings = svc.settings;
    } catch (e) {
      debugPrint('CONTROLLER: identity init failed: $e');
    }
  }

  /// Starts tracking. Returns null on success, or an error string; it NEVER
  /// throws so a plugin/OS failure can only surface as a message, never as a
  /// crash. The UI must have granted location before calling this.
  Future<String?> start() async {
    if (_running) return null;
    try {
      // Location permission is a hard requirement: geolocator's location FGS
      // is rejected by Android 14+ when runtime location is not granted.
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.unableToDetermine) {
        final granted = await Geolocator.requestPermission();
        if (granted == LocationPermission.denied ||
            granted == LocationPermission.deniedForever) {
          return 'permission_denied';
        }
      } else if (perm == LocationPermission.deniedForever) {
        return 'permission_denied';
      }

      // Core assets (bundled): corridor + snapper.
      try {
        corridor = await CorridorData.loadFromAssets();
        snapper = TrackSnapper(
          corridor!,
          cfg: SnapperConfig(
            // with a 20 s fix cadence the dead-reckoning (ESTIMATED) state
            // must not kick in between fixes: only after 1.5x the cadence.
            deadReckonKickInS: updateIntervalS * 1.5,
          ),
        );
      } catch (e) {
        debugPrint('CONTROLLER: corridor load failed: $e');
        return 'corridor_load_failed: $e';
      }

      // Persistence + optional sync, each guarded: they must never break
      // tracking.
      try {
        await Hive.initFlutter();
        outbox = await OutboxQueue.open(() => _deviceId);
      } catch (e) {
        debugPrint('CONTROLLER: outbox open failed: $e');
        outbox = null;
      }
      try {
        if (_settingsSvc == null) {
          final svc = SettingsService();
          await svc.load();
          _settingsSvc = svc;
        }
        _settings = _settingsSvc!.settings;
      } catch (e) {
        debugPrint('CONTROLLER: settings load failed: $e');
      }
      try {
        final cfg = await FirebaseConfig.load();
        if (outbox != null && _settingsSvc != null) {
          sync = SessionSyncService(
              client: RtdbClient(cfg),
              settings: _settingsSvc!,
              outbox: outbox!,
              deviceId: _deviceId);
          sync!.startFlushLoop();
        }
      } catch (e) {
        debugPrint('CONTROLLER: sync init failed: $e');
      }

      // GPS stream with geolocator's own location foreground service: this is
      // what keeps fixes flowing while the screen is off. A failure here is
      // non-fatal; the snapper still runs and the UI shows NO_FIX.
      try {
        _fixSub = Geolocator.getPositionStream(
          locationSettings: AndroidSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 0,
            intervalDuration: const Duration(seconds: updateIntervalS),
            foregroundNotificationConfig: const ForegroundNotificationConfig(
              notificationTitle: 'Rail PK Tracker',
              notificationText: 'Tracking train position…',
              notificationChannelName: _notifChannelName,
              enableWakeLock: true,
              setOngoing: true,
            ),
          ),
        ).listen(_onFix, onError: (Object e) {
          debugPrint('CONTROLLER: fix stream error: $e');
        }, cancelOnError: false);
      } catch (e) {
        debugPrint('CONTROLLER: fix stream setup failed: $e');
        return 'gps_stream_failed: $e';
      }

      // 1 s snapping tick — guarded so one bad tick never kills the engine.
      _tickTimer?.cancel();
      _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        try {
          final s = snapper;
          if (s == null) return;
          final r = s.tick(DateTime.now().millisecondsSinceEpoch);
          _last = r;
          _pushState(r);
        } catch (e, st) {
          debugPrint('CONTROLLER: tick failed: $e\n$st');
        }
      });

      _running = true;
      _restartBroadcastTimer();
      return null;
    } catch (e, st) {
      debugPrint('CONTROLLER: start failed: $e\n$st');
      await _stopInternal();
      return 'start_failed: $e';
    }
  }

  Future<void> stop() async {
    try {
      await _stopInternal();
    } catch (e) {
      debugPrint('CONTROLLER: stop failed: $e');
    }
  }

  Future<void> _stopInternal() async {
    try {
      await _fixSub?.cancel(); // also stops geolocator's foreground service
    } catch (_) {}
    _fixSub = null;
    _tickTimer?.cancel();
    _tickTimer = null;
    _broadcastTimer?.cancel();
    _broadcastTimer = null;
    try {
      sync?.stopFlushLoop();
    } catch (_) {}
    sync = null;
    outbox = null;
    snapper = null;
    _last = null;
    _running = false;
  }

  /// Settings changed elsewhere in the app: reload + restart the broadcast
  /// cadence. Never throws.
  Future<void> notifySettingsChanged() async {
    if (!_running) return;
    try {
      await _settingsSvc?.load();
      if (_settingsSvc != null) _settings = _settingsSvc!.settings;
      _restartBroadcastTimer();
    } catch (_) {}
  }

  void _restartBroadcastTimer() {
    _broadcastTimer?.cancel();
    _broadcastTimer =
        Timer.periodic(Duration(seconds: _settings.broadcastIntervalSec), (_) {
      _guardedBroadcast();
    });
  }

  Future<void> _guardedBroadcast() async {
    try {
      await _broadcast();
    } catch (e) {
      debugPrint('CONTROLLER: broadcast failed: $e');
    }
  }

  void _onFix(Position p) {
    try {
      final fix = SnapFix(
        lat: p.latitude,
        lon: p.longitude,
        accuracyM: p.accuracy,
        speedMs: p.speed >= 0 ? p.speed : 0,
        timestampMs: p.timestamp.millisecondsSinceEpoch,
      );
      _lastSpeedKmh = _speedFor(fix);
      final s = snapper;
      if (s == null) return;
      final r = s.process(fix);
      _last = r;
      _pushState(r);
    } catch (e) {
      debugPrint('CONTROLLER: onFix failed: $e');
    }
  }

  /// Speed for the HUD: prefer the GPS Doppler speed when the receiver
  /// reports one; otherwise derive it from the distance moved between
  /// consecutive fixes divided by the elapsed time (the "speed based on the
  /// 20 s update cadence").
  double _speedFor(SnapFix fix) {
    final gps = fix.speedMs * 3.6;
    final prev = _prevRaw;
    if (gps > 0.5 || prev == null || fix.timestampMs <= prev.$2) {
      return gps;
    }
    final dtS = (fix.timestampMs - prev.$2) / 1000.0;
    final distM = haversineM(prev.$1[0], prev.$1[1], fix.lat, fix.lon);
    final derived = distM / dtS * 3.6;
    // light smoothing between cadence updates
    _prevRaw = ([fix.lat, fix.lon], fix.timestampMs);
    return _lastSpeedKmh * 0.4 + derived * 0.6;
  }

  void _pushState(SnapResult r) {
    try {
      _stateCtrl?.add(_stateToMap(r));
    } catch (e) {
      debugPrint('CONTROLLER: pushState failed: $e');
    }
  }

  Map<String, dynamic> _stateToMap(SnapResult r) {
    final c = corridor;
    List<double> snapped = const [0.0, 0.0];
    if (c != null) {
      try {
        snapped = c.pkToLatLng(r.pkM);
      } catch (_) {}
    }
    return {
      'status': r.status.name,
      'info': r.info,
      'pk_m': r.pkM,
      'pk_formatted': formatPk(r.pkM + _settings.pkOffsetM),
      'offset_m': r.offsetM,
      'estimated': r.estimated,
      'direction': r.direction.name,
      'raw_lat': r.lastRawLat,
      'raw_lon': r.lastRawLon,
      'accuracy_m': r.lastAccuracyM,
      'snapped_lat': snapped[0],
      'snapped_lon': snapped[1],
      'speed_kmh': _lastSpeedKmh,
      'eta_min': _etaMin(r),
      'next_station': r.nextStation?.name ?? '',
      'next_station_ar': r.nextStation?.nameAr ?? '',
      'next_station_pk_m': r.nextStation?.pkM ?? 0,
      'distance_to_next_km': r.distanceToNextKm,
      'queued': outbox?.length ?? 0,
      'timestamp': r.timestampMs,
    };
  }

  /// ETA to the next station in minutes (speed over the 20 s cadence).
  double _etaMin(SnapResult r) {
    if (_lastSpeedKmh <= 2 || r.distanceToNextKm <= 0) return 0;
    return r.distanceToNextKm / _lastSpeedKmh * 60;
  }

  Future<void> _broadcast() async {
    final r = _last;
    if (r == null || r.lastRawLat == 0) return;
    final c = corridor;
    if (c == null) return;
    final out = outbox;
    final snc = sync;
    List<double> snapped;
    try {
      snapped = c.pkToLatLng(r.pkM);
    } catch (_) {
      snapped = const [0.0, 0.0];
    }
    _seq++;
    final now = DateTime.now().millisecondsSinceEpoch;
    final online = await _probeOnline();
    final payload = Payload(
      sessionId: (snc?.sessionId ?? '').isEmpty ? _deviceId : snc!.sessionId,
      deviceId: _deviceId,
      seq: _seq,
      corridor: 'RE_GHAIa_TADJENANET',
      status: Payload.statusName(r.status),
      direction: Payload.directionName(r.direction),
      rawLocation: {
        'lat': r.lastRawLat,
        'lng': r.lastRawLon,
        'accuracy_m': r.lastAccuracyM,
      },
      snappedLocation: {
        'lat': snapped[0],
        'lng': snapped[1],
        'offset_m': r.offsetM,
      },
      telemetry: {
        'pk_formatted': formatPk(r.pkM + _settings.pkOffsetM),
        'pk_m': r.pkM + _settings.pkOffsetM,
        'distance_from_reghaia_m': r.pkM,
        'speed_kmh': _lastSpeedKmh,
        'bearing_deg': 0,
        'next_station': r.nextStation?.name ?? '',
        'next_station_ar': r.nextStation?.nameAr ?? '',
        'distance_to_next_station_km': r.distanceToNextKm,
        'info': r.info,
      },
      queued: !online,
      fixTimestampUtc: r.timestampMs,
      sentTimestampUtc: now,
    );
    if (snc == null || out == null) {
      // No sync stack (init failed): skip broadcasting entirely.
      return;
    }
    await snc.broadcast(payload.toJson(), online);
    if (!online) {
      // remember seq state even when offline
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt('last_seq', _seq);
      } catch (_) {}
    }
  }

  Future<bool> _probeOnline() async {
    try {
      final s = await Socket.connect('1.1.1.1', 53,
          timeout: const Duration(seconds: 3));
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  String _newDeviceId(SharedPreferences prefs) {
    final id = 'dev-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    prefs.setString('device_id', id);
    return id;
  }
}
