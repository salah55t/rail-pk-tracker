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
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers/providers.dart';
import 'ui/corridor_painter.dart';
import 'ui/corridor_screen.dart';

Future<void> main() async {
  // Surface async errors instead of dying silently in release builds.
  await runZonedGuarded<Future<void>>(() async {
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      debugPrint('FLUTTER ERROR: ${details.exceptionAsString()}');
    };
    PlatformDispatcher.instance.onError = (e, st) {
      debugPrint('UNCAUGHT ERROR: $e');
      return true;
    };
    // Load persisted settings (language etc.) before the first frame.
    final container = ProviderContainer();
    await container.read(settingsServiceProvider).load();
    runApp(
        UncontrolledProviderScope(container: container, child: const RailPkApp()));
  }, (e, st) {
    debugPrint('ZONE ERROR: $e');
  });
}

class RailPkApp extends ConsumerWidget {
  const RailPkApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
