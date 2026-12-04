import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/corridor.dart';
import '../services/settings_service.dart';
import '../services/tracking_controller.dart';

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

final trackingControllerProvider =
    Provider<TrackingController>((ref) => TrackingController());

/// Live snap state pushed by the tracking engine.
final snapStateProvider = StreamProvider<Map<String, dynamic>>((ref) {
  final controller = ref.watch(trackingControllerProvider);
  return controller.state();
});
