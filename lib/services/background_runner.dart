/// Background service bootstrap on the MAIN isolate: configure + start,
/// and a controller the UI can use to send commands / receive state.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';

import '../services/tracking_service.dart';

class BackgroundRunner {
  static const notificationChannelId = 'railpk_foreground';

  final FlutterBackgroundService _svc = FlutterBackgroundService();
  FlutterBackgroundService get svc => _svc;

  /// Configure + start the tracking service. Returns an error string, or null
  /// on success. The explicit location foregroundServiceType avoids relying
  /// on manifest-type resolution on OEM builds; the guard prevents any plugin
  /// exception from crashing the UI.
  Future<String?> configureAndStart() async {
    try {
      await _svc.configure(
        androidConfiguration: AndroidConfiguration(
          onStart: trackingServiceEntry,
          isForegroundMode: true,
          autoStart: false,
          autoStartOnBoot: false,
          notificationChannelId: notificationChannelId,
          initialNotificationTitle: 'Rail PK Tracker',
          initialNotificationContent: 'Initializing tracking…',
          foregroundServiceNotificationId: 1,
          foregroundServiceTypes: [AndroidForegroundType.location],
        ),
        iosConfiguration: IosConfiguration(), // Android-only deliverable
      );
    } catch (e, st) {
      debugPrint('RUNNER: configure failed: $e\n$st');
      return 'configure_failed: $e';
    }
    try {
      final ok = await _svc.startService();
      if (!ok) return 'start_failed: plugin returned false';
    } catch (e, st) {
      debugPrint('RUNNER: startService failed: $e\n$st');
      return 'start_failed: $e';
    }
    // Give the Android service a moment, then verify it is actually running.
    for (var i = 0; i < 6; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      try {
        if (await _svc.isRunning()) return null;
      } catch (_) {}
    }
    return 'start_failed: service did not come up';
  }

  Future<void> stop() async {
    try {
      _svc.invoke('stop');
    } catch (_) {}
  }

  Future<void> notifySettingsChanged() async {
    try {
      _svc.invoke('SETTINGS_UPDATED', {});
    } catch (_) {}
  }

  Stream<Map<String, dynamic>> snapState() =>
      _svc.on('SNAP_STATE').map((e) => Map<String, dynamic>.from(e ?? <String, dynamic>{}));

  Stream<Map<String, dynamic>> permissionState() =>
      _svc.on('PERMISSION_STATE').map((e) => Map<String, dynamic>.from(e ?? <String, dynamic>{}));

  Future<bool> get isRunning => _svc.isRunning();
}
