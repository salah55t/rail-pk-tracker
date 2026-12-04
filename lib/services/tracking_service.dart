/// Foreground tracking pipeline that runs INSIDE the background-service
/// isolate: 1 Hz fixes -> snapper -> notification update (15 s) -> payload
/// broadcast at the configured interval (offline payloads go to the outbox).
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

  Future<void> run() async {
    DartPluginRegistrant.ensureInitialized();
    await Hive.initFlutter();
    final prefs = await SharedPreferences.getInstance();
    _deviceId = prefs.getString('device_id') ?? _newDeviceId(prefs);
    final settingsSvc = SettingsService();
    await settingsSvc.load();
    _settings = settingsSvc.settings;

    corridor = await CorridorData.loadFromAssets();
    snapper = TrackSnapper(corridor);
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
        intervalDuration: Duration(seconds: 1),
      ),
    ).listen(_onFix, onError: (_) {});

    _restartBroadcastTimer();
    await _updateNotification();
  }

  void _restartBroadcastTimer() {
    _broadcastTimer?.cancel();
    _broadcastTimer = Timer.periodic(
        Duration(minutes: _settings.broadcastIntervalMin), (_) => _broadcast());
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
    _lastSpeedKmh = fix.speedMs * 3.6;
    final r = snapper.process(fix);
    _last = r;
    _pushState(r);
  }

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
        'next_station': r.nextStation?.name ?? '',
        'next_station_ar': r.nextStation?.nameAr ?? '',
        'next_station_pk_m': r.nextStation?.pkM ?? 0,
        'distance_to_next_km': r.distanceToNextKm,
        'queued': outbox.length,
        'timestamp': r.timestampMs,
      };

  double _lastSpeedKmh = 0;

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
