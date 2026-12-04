/// Foreground tracking pipeline that runs INSIDE the background-service
/// isolate: GPS fixes every 20 s -> snapper -> notification update -> payload
/// broadcast every 20 s (offline payloads go to the outbox).
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui';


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

class TrackingEngine {
  final ServiceInstance service;
  late CorridorData corridor;
  late TrackSnapper snapper;
  late OutboxQueue outbox;
  late SessionSyncService sync;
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
    DartPluginRegistrant.ensureInitialized();
    await Hive.initFlutter();
    final prefs = await SharedPreferences.getInstance();
    _deviceId = prefs.getString('device_id') ?? _newDeviceId(prefs);
    final settingsSvc = SettingsService();
    await settingsSvc.load();
    _settings = settingsSvc.settings;

    corridor = await CorridorData.loadFromAssets();
    snapper = TrackSnapper(
        corridor,
        cfg: SnapperConfig(
          // with a 20 s fix cadence the dead-reckoning (ESTIMATED) state must
          // not kick in between fixes: only after 1.5x the cadence.
          deadReckonKickInS: updateIntervalS * 1.5,
        ));
    outbox = await OutboxQueue.open(() => _deviceId);

    final cfg = await FirebaseConfig.load();
    sync = SessionSyncService(
        client: RtdbClient(cfg), settings: settingsSvc, outbox: outbox, deviceId: _deviceId);
    sync.startFlushLoop();

    service.on('stop').listen((_) async {
      await _fixSub?.cancel();
      _tickTimer?.cancel();
      _broadcastTimer?.cancel();
      sync.stopFlushLoop();
      await service.stopSelf();
    });
    service.on('SETTINGS_UPDATED').listen((event) async {
      await settingsSvc.load();
      _settings = settingsSvc.settings;
      _restartBroadcastTimer();
    });

    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final r = snapper.tick(DateTime.now().millisecondsSinceEpoch);
      _last = r;
      _pushState(r);
    });

    await _ensurePermissions();
    _fixSub = Geolocator.getPositionStream(
      locationSettings: AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 0,
        intervalDuration: const Duration(seconds: updateIntervalS),
      ),
    ).listen(_onFix, onError: (_) {});

    _restartBroadcastTimer();
    await _updateNotification();
  }

  void _restartBroadcastTimer() {
    _broadcastTimer?.cancel();
    _broadcastTimer = Timer.periodic(
        Duration(seconds: _settings.broadcastIntervalSec), (_) => _broadcast());
  }

  Future<void> _ensurePermissions() async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    service.invoke('PERMISSION_STATE', {
      'permission': perm.name,
      'serviceEnabled': await Geolocator.isLocationServiceEnabled(),
    });
  }

  void _onFix(Position p) {
    final fix = SnapFix(
      lat: p.latitude,
      lon: p.longitude,
      accuracyM: p.accuracy,
      speedMs: p.speed >= 0 ? p.speed : 0,
      timestampMs: p.timestamp.millisecondsSinceEpoch,
    );
    _lastSpeedKmh = _speedFor(fix);
    final r = snapper.process(fix);
    _last = r;
    _pushState(r);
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
    service.invoke('SNAP_STATE', _stateToMap(r));
  }

  Map<String, dynamic> _stateToMap(SnapResult r) => {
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
        'snapped_lat': corridor.pkToLatLng(r.pkM)[0],
        'snapped_lon': corridor.pkToLatLng(r.pkM)[1],
        'speed_kmh': _lastSpeedKmh,
        'eta_min': _etaMin(r),
        'next_station': r.nextStation?.name ?? '',
        'next_station_ar': r.nextStation?.nameAr ?? '',
        'next_station_pk_m': r.nextStation?.pkM ?? 0,
        'distance_to_next_km': r.distanceToNextKm,
        'queued': outbox.length,
        'timestamp': r.timestampMs,
      };

  double _lastSpeedKmh = 0;

  /// ETA to the next station in minutes (speed over the 20 s cadence).
  double _etaMin(SnapResult r) {
    if (_lastSpeedKmh <= 2 || r.distanceToNextKm <= 0) return 0;
    return r.distanceToNextKm / _lastSpeedKmh * 60;
  }

  Future<void> _broadcast() async {
    final r = _last;
    if (r == null || r.lastRawLat == 0) return;
    final snapped = corridor.pkToLatLng(r.pkM);
    _seq++;
    final now = DateTime.now().millisecondsSinceEpoch;
    final online = await _probeOnline();
    final payload = Payload(
      sessionId: sync.sessionId.isEmpty ? _deviceId : sync.sessionId,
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
    await sync.broadcast(payload.toJson(), online);
    if (!online) {
      // remember seq state even when offline
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('last_seq', _seq);
    }
    await _updateNotification();
  }

  Future<bool> _probeOnline() async {
    try {
      final s = await Socket.connect('1.1.1.1', 53, timeout: const Duration(seconds: 3));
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

/// Entry point of the background isolate (referenced by background_runner).
Future<void> trackingServiceEntry(ServiceInstance service) async {
  final engine = TrackingEngine(service);
  await engine.run();
}
