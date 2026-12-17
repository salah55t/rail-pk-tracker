import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/corridor.dart';
import '../services/arrival_alarm_service.dart';
import '../services/settings_service.dart';
import '../services/track_recorder_service.dart';
import '../services/tracking_controller.dart';
import '../services/waypoint_service.dart';

/// Riverpod wiring for the main isolate (tracking runs here too — no
/// background-service isolate since the crash fix).
final settingsServiceProvider =
    ChangeNotifierProvider<SettingsService>((ref) => SettingsService());

final appSettingsProvider = Provider<AppSettings>((ref) {
  ref.watch(settingsServiceProvider);
  final svc = ref.read(settingsServiceProvider);
  return svc.settings;
});

final corridorProvider = FutureProvider<CorridorData>((ref) async {
  return CorridorData.loadFromAssets();
});

/// User reference points (v1.3.8 "pro map"): long-press pins, persisted
/// offline. Loads lazily on first watch. Riverpod disposes the
/// ChangeNotifier automatically when the provider is destroyed.
final waypointsProvider = ChangeNotifierProvider<WaypointService>((ref) {
  final svc = WaypointService();
  svc.load();
  return svc;
});

/// v1.4.5: GPS track recorder. Subscribes to the tracking engine's state
/// stream directly (controller hook, not a widget listener) so a trip keeps
/// being recorded while the screen is off — same reason the arrival alarm
/// hooks the controller. The hook is removed when the provider is disposed.
final trackRecorderProvider =
    ChangeNotifierProvider<TrackRecorderService>((ref) {
  final svc = TrackRecorderService();
  svc.load();
  final controller = ref.watch(trackingControllerProvider);
  void hook(Map<String, dynamic> m) {
    final lat = (m['raw_lat'] as num?)?.toDouble() ?? 0;
    final lon = (m['raw_lon'] as num?)?.toDouble() ?? 0;
    if (lat == 0 || lon == 0) return;
    svc.addFix(
      lat,
      lon,
      (m['accuracy_m'] as num?)?.toDouble() ?? 0,
      (m['timestamp'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }

  controller.addStateHook(hook);
  ref.onDispose(() => controller.removeStateHook(hook));
  return svc;
});

final trackingControllerProvider =
    Provider<TrackingController>((ref) => TrackingController());

/// Live snap state pushed by the tracking engine.
final snapStateProvider = StreamProvider<Map<String, dynamic>>((ref) {
  final controller = ref.watch(trackingControllerProvider);
  return controller.state();
});

/// Arrival alarm (v1.3.0): armed by the alarm screen; evaluates the snap
/// state pushed by the tracking controller and fires the native ringer +
/// optional SMS. The provider keeps it alive for the whole app session and
/// wires its position hook into the tracking controller exactly once.
final arrivalAlarmProvider =
    ChangeNotifierProvider<ArrivalAlarmService>((ref) {
  final svc = ArrivalAlarmService();
  // Restore the persisted configuration (and an armed-not-yet-fired alarm).
  // load() never throws and notifies when done; the provider itself disposes
  // the ChangeNotifier, so only the controller hook is cleaned up here.
  svc.load();
  final controller = ref.watch(trackingControllerProvider);
  controller.onStateUpdate = svc.evaluateState;
  ref.onDispose(() {
    controller.onStateUpdate = null;
  });
  return svc;
});
