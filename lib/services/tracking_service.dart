/// Foreground tracking pipeline that runs INSIDE the background-service
/// isolate: GPS fixes every 20 s -> snapper -> notification update -> payload
/// broadcast every 20 s (offline payloads go to the outbox).
///
/// CRASH HARDENING (the plugin's Dart `entrypoint` does NOT await the onStart
/// callback, so any uncaught async error here escapes into the background
/// engine and can kill the whole app process; after a process death the
/// plugin's WatchdogReceiver respawns the service every 5 s -> crash loop that
/// also kills the app on re-open). Therefore EVERY step below is wrapped and
/// the isolate runs inside runZonedGuarded; a fatal init failure marks the
/// service as manually stopped (stopSelf) which prevents the respawn loop.
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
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

/// Entry point of the background isolate (referenced by background_runner).
///
/// The plugin does not await this callback, so we own error containment here:
/// zone guard + Flutter/Platform error handlers + fully guarded engine run.
Future<void> trackingServiceEntry(ServiceInstance service) async {
  // Error containment for the background engine (mirrors main()).
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('SERVICE FLUTTER ERROR: ${details.exceptionAsString()}');
  };
  PlatformDispatcher.instance.onError = (e, st) {
    debugPrint('SERVICE UNCAUGHT ERROR: $e');
    return true; // handled — never let it escape to the engine
  };
  await runZonedGuarded<Future<void>>(
    () async {
      final engine = TrackingEngine(service);
      await engine.run();
    },
    (e, st) async {
      debugPrint('SERVICE ZONE ERROR: $e');
      // Fatal engine error: mark the service as manually stopped so the
      // plugin's WatchdogReceiver stops respawning a crashing process.
      await safeFatalStop(service, e);
    },
  );
}

/// Best-effort shutdown of a fatally wounded service isolate. Every call is
/// guarded: nothing here may throw.
Future<void> safeFatalStop(ServiceInstance service, Object cause) async {
  try {
    if (service is AndroidServiceInstance) {
      await (service as AndroidServiceInstance).setForegroundNotificationInfo(
        title: 'Rail PK Tracker',
        content: 'Tracking stopped: $cause',
      );
    }
  } catch (_) {}
  try {
    await service.stopSelf(); // Java side: isManuallyStopped=true, watchdog removed
  } catch (_) {}
}

class TrackingEngine {
  final ServiceInstance service;
  CorridorData? corridor;
  TrackSnapper? snapper;
  OutboxQueue? outbox;
  SessionSyncService? sync;
  Timer? _tickTimer;
  Timer? _broadcastTimer;
  StreamSubscription<Position>? _fixSub;
  SnapResult? _last;
  int _seq = 0;
  String _deviceId = '';
  AppSettings _settings = const AppSettings();

  TrackingEngine(this.service);

  /// Position/broadcast cadence (default 20 s per product request).
  static const updateIntervalS = 20;

  Future<void> run() async {
    try {
      DartPluginRegistrant.ensureInitialized();
    } catch (e) {
      debugPrint('ENGINE: plugin registrant failed: $e');
    }

    // Settings + device id (must succeed; degraded behaviour otherwise).
    SharedPreferences prefs;
    try {
      await Hive.initFlutter();
      prefs = await SharedPreferences.getInstance();
      _deviceId = prefs.getString('device_id') ?? _newDeviceId(prefs);
      final settingsSvc = SettingsService();
      await settingsSvc.load();
      _settings = settingsSvc.settings;
      _settingsSvc = settingsSvc;
    } catch (e) {
      debugPrint('ENGINE: prefs/settings init failed: $e');
    }

    // Corridor + snapper (core feature; assets are bundled so this should
    // always work, but never let a failure escape).
    try {
      corridor = await CorridorData.loadFromAssets();
      snapper = TrackSnapper(
        corridor!,
        cfg: SnapperConfig(
          // with a 20 s fix cadence the dead-reckoning (ESTIMATED) state must
          // not kick in between fixes: only after 1.5x the cadence.
          deadReckonKickInS: updateIntervalS * 1.5,
        ),
      );
    } catch (e) {
      debugPrint('ENGINE: corridor load failed: $e');
    }

    // Offline outbox.
    try {
      outbox = await OutboxQueue.open(() => _deviceId);
    } catch (e) {
      debugPrint('ENGINE: outbox open failed: $e');
    }

    // Optional cloud sync — must never break tracking.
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
      debugPrint('ENGINE: sync init failed: $e');
    }

    service.on('stop').listen((_) async {
      await _shutdown();
    });
    service.on('SETTINGS_UPDATED').listen((event) async {
      try {
        await _settingsSvc?.load();
        if (_settingsSvc != null) _settings = _settingsSvc!.settings;
        _restartBroadcastTimer();
      } catch (_) {}
    });

    // 1 s snapping tick — guarded so one bad tick never kills the engine.
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      try {
        final s = snapper;
        if (s == null) return;
        final r = s.tick(DateTime.now().millisecondsSinceEpoch);
        _last = r;
        _pushState(r);
      } catch (e, st) {
        debugPrint('ENGINE: tick failed: $e\n$st');
      }
    });

    // Permission state is REPORTED only: requesting permissions from a
    // service isolate (no Activity) is unsafe. The UI has already granted
    // location before the service was started.
    await _reportPermissions();

    // GPS stream — a failure here is non-fatal; the snapper still runs and
    // the UI shows NO_FIX.
    try {
      _fixSub = Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 0,
          intervalDuration: const Duration(seconds: updateIntervalS),
        ),
      ).listen(_onFix, onError: (Object e) {
        debugPrint('ENGINE: fix stream error: $e');
      }, cancelOnError: false);
    } catch (e) {
      debugPrint('ENGINE: fix stream setup failed: $e');
    }

    _restartBroadcastTimer();
    await _updateNotification();
  }

  SettingsService? _settingsSvc;

  Future<void> _shutdown() async {
    try {
      await _fixSub?.cancel();
    } catch (_) {}
    _tickTimer?.cancel();
    _broadcastTimer?.cancel();
    try {
      sync?.stopFlushLoop();
    } catch (_) {}
    try {
      await service.stopSelf();
    } catch (_) {}
  }

  /// Report the current permission/location-service state to the UI without
  /// ever requesting anything from the background isolate.
  Future<void> _reportPermissions() async {
    try {
      final perm = await Geolocator.checkPermission();
      service.invoke('PERMISSION_STATE', {
        'permission': perm.name,
        'serviceEnabled': await Geolocator.isLocationServiceEnabled(),
      });
    } catch (e) {
      debugPrint('ENGINE: permission check failed: $e');
    }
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
      debugPrint('ENGINE: broadcast failed: $e');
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
      debugPrint('ENGINE: onFix failed: $e');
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

  (List<double>, int)? _prevRaw;

  void _pushState(SnapResult r) {
    try {
      service.invoke('SNAP_STATE', _stateToMap(r));
    } catch (e) {
      debugPrint('ENGINE: pushState failed: $e');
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

  double _lastSpeedKmh = 0;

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
    await _updateNotification();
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

  Future<void> _updateNotification() async {
    final r = _last;
    if (r == null) return;
    try {
      if (service is AndroidServiceInstance) {
        final pk = formatPk(r.pkM + _settings.pkOffsetM);
        final speedKmh = _lastSpeedKmh.round();
        await (service as AndroidServiceInstance).setForegroundNotificationInfo(
          title: 'Rail PK Tracker - $pk',
          content: '$speedKmh km/h | ${r.status.name}'
              '${r.nextStation != null ? " | ${r.nextStation!.name}" : ""}',
        );
      }
    } catch (_) {}
  }

  String _newDeviceId(SharedPreferences prefs) {
    final id = 'dev-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    prefs.setString('device_id', id);
    return id;
  }
}
