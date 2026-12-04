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
