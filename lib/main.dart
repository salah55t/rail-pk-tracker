// ignore_for_file: deprecated_member_use

/// Rail PK Tracker — real-time train chainage (PK) tracking on the
/// Réghaïa → Tadjenant corridor. Snapping and PK computation run fully
/// offline against the bundled OSM corridor. The UI is a black neon
/// corridor view (no map tiles).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers/providers.dart';
import 'services/tracking_service_control.dart';
import 'ui/corridor_painter.dart';
import 'ui/corridor_screen.dart';
import 'ui/liquid_glass.dart';

Future<void> main() async {
  // Surface async errors instead of dying silently in release builds.
  await runZonedGuarded<Future<void>>(() async {
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      debugPrint('FLUTTER ERROR: ${details.exceptionAsString()}');
      // v1.4.7: mirror Dart-side errors into the on-device crash log
      // (Settings -> Error log / Android/data/.../files/crash_log.txt) so a
      // device-only startup failure can be diagnosed without adb.
      unawaited(TrackingServiceControl.log(
          'dart-error: ${details.exceptionAsString()}'));
    };
    PlatformDispatcher.instance.onError = (e, st) {
      debugPrint('UNCAUGHT ERROR: $e');
      unawaited(TrackingServiceControl.log('dart-uncaught: $e'));
      return true;
    };
    // v1.4.7 crash-loop watchdog FIRST (it must run even if everything
    // below fails): 2+ consecutive boots without a rendered frame open in
    // SAFE MODE (glass blur disabled).
    await BootWatchdog.beforeRunApp();
    // Load persisted settings (language etc.) before the first frame.
    // v1.4.7: guarded + timeout — ANY failure here falls back to defaults
    // and runApp() ALWAYS runs (this used to be an unprotected await that
    // could keep the app from ever opening).
    final container = ProviderContainer();
    try {
      await container
          .read(settingsServiceProvider)
          .load()
          .timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('BOOT: settings load failed, using defaults: $e');
      unawaited(TrackingServiceControl.log('settings load failed: $e'));
    }
    // v1.4.7: glass effects = user setting AND not in safe mode.
    LiquidGlassFX.enabled = container
            .read(settingsServiceProvider)
            .settings
            .glassEffects &&
        !BootWatchdog.safeMode;
    runApp(
        UncontrolledProviderScope(container: container, child: const RailPkApp()));
  }, (e, st) {
    debugPrint('ZONE ERROR: $e');
    unawaited(TrackingServiceControl.log('zone: $e'));
  });
}

/// v1.4.7 boot watchdog: every boot increments a persisted counter; a boot
/// that reaches the first frame resets it (see RailPkApp.build). Two
/// consecutive boots without a rendered frame flip SAFE MODE on — the app
/// opens WITHOUT the glass blur (the heaviest rendering tech in v1.4.6),
/// so a weak GPU / bad driver interaction can never keep the app from
/// opening again. Best-effort: any failure is swallowed — the watchdog
/// must never itself block the boot.
class BootWatchdog {
  static const _kBootFails = 'boot_fail_count';

  /// True when the previous boots crashed before the first frame: this
  /// boot runs with the glass effects forced off.
  static bool safeMode = false;

  static Future<void> beforeRunApp() async {
    try {
      final p = await SharedPreferences.getInstance()
          .timeout(const Duration(seconds: 6));
      final fails = p.getInt(_kBootFails) ?? 0;
      safeMode = fails >= 2;
      await p.setInt(_kBootFails, fails + 1);
      if (safeMode) {
        debugPrint('BOOT: safe mode after $fails failed boot(s)');
        unawaited(TrackingServiceControl.log(
            'boot watchdog: safe mode (consecutive failed boots: $fails)'));
      }
    } catch (_) {
      // prefs unavailable -> normal boot, no rescue possible this time.
    }
  }

  /// Called once the first frame HAS rendered (RailPkApp.build) — this
  /// boot reached the UI, so the consecutive-failure counter resets.
  static Future<void> markBootOk() async {
    try {
      final p = await SharedPreferences.getInstance()
          .timeout(const Duration(seconds: 6));
      await p.setInt(_kBootFails, 0);
    } catch (_) {}
  }
}

var _bootOkScheduled = false;

class RailPkApp extends ConsumerWidget {
  const RailPkApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // v1.4.7: the FIRST rendered frame proves this boot reached the UI —
    // reset the crash-loop counter (scheduled once, fire-and-forget).
    if (!_bootOkScheduled) {
      _bootOkScheduled = true;
      WidgetsBinding.instance
          .addPostFrameCallback((_) => BootWatchdog.markBootOk());
    }
    final settings = ref.watch(settingsServiceProvider);
    final lang = settings.settings.languageCode;

    return MaterialApp(
      title: 'Rail PK Tracker',
      debugShowCheckedModeBanner: false,
      locale: Locale(lang),
      supportedLocales: const [Locale('ar'), Locale('fr'), Locale('en')],
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: CorridorPainter.neonGreen,
          secondary: CorridorPainter.neonRed,
          surface: Colors.black,
        ),
      ),
      home: const CorridorScreen(),
    );
  }
}
