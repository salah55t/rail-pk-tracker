/// Background service bootstrap on the MAIN isolate: configure + start,
/// and a controller the UI can use to send commands / receive state.
library;

import 'dart:async';

import 'package:flutter_background_service/flutter_background_service.dart';

import '../services/tracking_service.dart';

class BackgroundRunner {
  static const notificationChannelId = 'railpk_foreground';

  final FlutterBackgroundService _svc = FlutterBackgroundService();
  FlutterBackgroundService get svc => _svc;

  Future<void> configureAndStart() async {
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
      ),
      iosConfiguration: IosConfiguration(), // Android-only deliverable
    );
    await _svc.startService();
  }

  Future<void> stop() async {
    _svc.invoke('stop');
  }

  Future<void> notifySettingsChanged() async {
    _svc.invoke('SETTINGS_UPDATED', {});
  }

  Stream<Map<String, dynamic>> snapState() =>
      _svc.on('SNAP_STATE').map((e) => Map<String, dynamic>.from(e ?? <String, dynamic>{}));

  Stream<Map<String, dynamic>> permissionState() =>
      _svc.on('PERMISSION_STATE').map((e) => Map<String, dynamic>.from(e ?? <String, dynamic>{}));

  Future<bool> get isRunning => _svc.isRunning();
}
