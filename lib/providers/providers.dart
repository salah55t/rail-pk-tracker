import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/corridor.dart';
import '../services/background_runner.dart';
import '../services/settings_service.dart';

/// Riverpod wiring for the UI isolate.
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

final backgroundRunnerProvider =
    Provider<BackgroundRunner>((ref) => BackgroundRunner());

/// Live snap state pushed by the background service isolate.
final snapStateProvider = StreamProvider<Map<String, dynamic>>((ref) {
  final runner = ref.watch(backgroundRunnerProvider);
  return runner.snapState();
});
