import 'package:flutter/services.dart';

/// Thin, fully guarded wrapper around the native tracking foreground service
/// (`TrackingService.kt`) and the device diagnostics log. Every call never
/// throws and never hangs: a native failure degrades to `false` / empty, so
/// tracking keeps running in the foreground regardless.
class TrackingServiceControl {
  static const _channel =
      MethodChannel('dz.railpk.rail_pk_tracker/tracking_service');

  /// Starts the location foreground service that keeps the process (and GPS
  /// fixes) alive while the screen is off. Returns false if the OS refused —
  /// the app then simply tracks while visible, without crashing.
  static Future<bool> start() async {
    try {
      final ok = await _channel
          .invokeMethod<bool>('startTrackingService')
          .timeout(const Duration(seconds: 5), onTimeout: () => false);
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Stops the foreground service (called when tracking stops).
  static Future<void> stop() async {
    try {
      await _channel
          .invokeMethod('stopTrackingService')
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  /// v1.4.0: asks the GNSS chip to re-inject TIME assistance (AGPS) before
  /// a fix request. Field device dev-mxc25i10 runs its clock ~6.8 s behind
  /// GPS time and without network assistance many chips converge much
  /// slower. Vendor-dependent: unsupported commands are swallowed natively
  /// and only reflected in the diagnostics log. Never throws.
  ///
  /// v1.4.1: the native side also clears STALE aiding data (last fix older
  /// than ~2 h) and requests PSDS/XTRA orbit injection — every command is
  /// independent and only logged.
  static Future<void> agpsAssist() async {
    try {
      await _channel
          .invokeMethod('agpsAssist')
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  /// v1.4.1: opens the network-provider assist window (see NetAssist in
  /// MainActivity.kt): instant approximate position + wakes the network
  /// location stack while GNSS acquires. [durationSec] auto-stops the
  /// window natively; never throws.
  static Future<void> netAssistStart({int durationSec = 150}) async {
    try {
      await _channel.invokeMethod('netAssistStart', {'duration_sec': durationSec})
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  /// v1.4.1: closes the network assist window (called on stop / after the
  /// first accepted GPS fix). Never throws.
  static Future<void> netAssistStop() async {
    try {
      await _channel
          .invokeMethod('netAssistStop')
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// v1.4.1: last network assist fix (lat/lon/acc_m/age_ms/fixes/active) or
  /// null. Never throws.
  static Future<Map<String, dynamic>?> netAssistStatus() async {
    try {
      final r = await _channel
          .invokeMethod('netAssistStatus')
          .timeout(const Duration(seconds: 3));
      if (r is Map) return Map<String, dynamic>.from(r);
      return null;
    } catch (_) {
      return null;
    }
  }

  /// v1.4.1: last satellite counters from the tracking service
  /// (has/used/view/avg_cn0; -1 = no status yet). Never throws.
  static Future<Map<String, dynamic>?> gnssStatus() async {
    try {
      final r = await _channel
          .invokeMethod('getGnssStatus')
          .timeout(const Duration(seconds: 3));
      if (r is Map) return Map<String, dynamic>.from(r);
      return null;
    } catch (_) {
      return null;
    }
  }

  /// v1.4.2: live device network status for the main-screen status panel
  /// (connected/type: wifi|cellular|ethernet|none|other + internet: whether
  /// the OS validated actual reachability). null = unknown. Never throws.
  static Future<Map<String, dynamic>?> networkStatus() async {
    try {
      final r = await _channel
          .invokeMethod('getNetworkStatus')
          .timeout(const Duration(seconds: 3));
      if (r is Map) return Map<String, dynamic>.from(r);
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Appends a line to the on-device diagnostics log
  /// (Settings -> Error log shows it).
  static Future<void> log(String message) async {
    try {
      await _channel.invokeMethod('appendLog', {'message': message})
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// Reads the whole diagnostics log (empty string when none).
  static Future<String> readLog() async {
    try {
      final s = await _channel.invokeMethod<String>('readLog')
          .timeout(const Duration(seconds: 5), onTimeout: () => '');
      return s ?? '';
    } catch (_) {
      return '';
    }
  }

  /// Clears the diagnostics log.
  static Future<void> clearLog() async {
    try {
      await _channel
          .invokeMethod('clearLog')
          .timeout(const Duration(seconds: 3));
    } catch (_) {}
  }
}
