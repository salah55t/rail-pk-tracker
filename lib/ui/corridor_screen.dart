/// Main screen: full-line neon corridor view on a black background with the
/// live train as a red dot, station names along the line, and a dark HUD
/// showing PK, speed and the ETA to the next station. Position/broadcast
/// updates follow the configured cadence (default: every 20 s).
library;

import 'package:flutter/material.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../models/corridor.dart';
import '../providers/providers.dart';
import '../services/settings_service.dart';
import 'corridor_painter.dart';
import 'pairing_screen.dart';
import 'settings_screen.dart';

class CorridorScreen extends ConsumerStatefulWidget {
  const CorridorScreen({super.key});

  @override
  ConsumerState<CorridorScreen> createState() => _CorridorScreenState();
}

class _CorridorScreenState extends ConsumerState<CorridorScreen> {
  bool _tracking = false;

  Future<bool> _ensurePermissions() async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.unableToDetermine) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      return false;
    }
    // Two-step background permission: rationale dialog first.
    if (perm == LocationPermission.whileInUse) {
      if (!mounted) return false;
      final l = AppLocalizations.of(context)!;
      final goOn = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          backgroundColor: const Color(0xFF101010),
          title: Text(l.permissionNeeded),
          content: Text(l.backgroundRationale),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.cancel)),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.ok)),
          ],
        ),
      );
      if (goOn == true && mounted) {
        await Geolocator.requestPermission();
      }
    }
    return true;
  }

  Future<void> _toggleTracking() async {
    final runner = ref.read(backgroundRunnerProvider);
    if (_tracking) {
      await runner.stop();
      if (mounted) setState(() => _tracking = false);
      return;
    }
    final ok = await _ensurePermissions();
    if (!ok && mounted) {
      final l = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l.permissionNeeded)));
      return;
    }
    await runner.configureAndStart();
    if (mounted) setState(() => _tracking = true);
  }

  String _statusText(String status, AppLocalizations l) {
    switch (status) {
      case 'onTrack':
        return l.statusOnTrack;
      case 'offTrack':
        return l.statusOffTrack;
      case 'estimated':
        return l.statusEstimated;
      case 'lowAccuracy':
        return l.statusLowAccuracy;
      case 'noFix':
        return l.statusNoFix;
      case 'stopped':
        return l.statusStopped;
    }
    return l.statusNoFix;
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'onTrack':
        return CorridorPainter.neonGreen;
      case 'estimated':
        return Colors.orange.shade600;
      case 'offTrack':
        return CorridorPainter.neonRed;
      case 'lowAccuracy':
        return Colors.amber.shade600;
      case 'stopped':
        return Colors.blueGrey;
      default:
        return Colors.grey.shade600;
    }
  }

  String _directionText(String d, AppLocalizations l) {
    switch (d) {
      case 'eastbound':
        return l.directionEast;
      case 'westbound':
        return l.directionWest;
      default:
        return l.directionStopped;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final corridorAsync = ref.watch(corridorProvider);
    final snapAsync = ref.watch(snapStateProvider);
    final settings = ref.watch(appSettingsProvider);

    final snap = snapAsync.asData?.value;
    final hasFix = snap != null && (snap['raw_lat'] as double? ?? 0) != 0;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(l.appName,
            style: const TextStyle(
                color: CorridorPainter.neonGreen,
                fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings, color: Colors.white70),
            tooltip: l.settings,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const SettingsScreen())),
          ),
          IconButton(
            icon: const Icon(Icons.link, color: Colors.white70),
            tooltip: l.pairing,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const PairingScreen())),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(child: corridorAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(
                child: Text('Corridor load error: $e',
                    style: const TextStyle(color: Colors.redAccent))),
            data: (corridor) => _buildCorridorView(corridor, snap, hasFix),
          )),
          _buildHud(l, snap, hasFix, settings),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: _tracking ? CorridorPainter.neonRed : Colors.black,
        foregroundColor:
            _tracking ? Colors.black : CorridorPainter.neonGreen,
        icon: Icon(_tracking ? Icons.stop : Icons.play_arrow),
        label: Text(_tracking ? l.stopTracking : l.startTracking),
        onPressed: _toggleTracking,
      ),
    );
  }

  Widget _buildCorridorView(
      CorridorData corridor, Map<String, dynamic>? snap, bool hasFix) {
    final trains = <TrainDot>[];
    if (hasFix && snap != null) {
      trains.add(TrainDot(
        pkM: (snap['pk_m'] as num?)?.toDouble() ?? 0,
        rawLat: snap['raw_lat'] as double?,
        rawLon: snap['raw_lon'] as double?,
        accuracyM: (snap['accuracy_m'] as num?)?.toDouble(),
        label: (snap['pk_formatted'] as String?) ?? '',
      ));
    }
    // precompute station labels (must not look up inherited widgets during
    // the paint phase)
    final labels = {for (final s in corridor.stations) s: _labelFor(s)};
    return InteractiveViewer(
      boundaryMargin: const EdgeInsets.all(80),
      maxScale: 8,
      minScale: 0.5,
      child: CustomPaint(
        size: Size.infinite,
        painter: CorridorPainter(
          corridor: corridor,
          trains: trains,
          stationLabel: (s) => labels[s] ?? s.name,
        ),
      ),
    );
  }

  String _labelFor(Station s) {
    final code = Localizations.localeOf(context).languageCode;
    if (code == 'ar') return s.nameAr.isNotEmpty ? s.nameAr : s.name;
    return s.name;
  }

  Widget _buildHud(AppLocalizations l, Map<String, dynamic>? snap,
      bool hasFix, AppSettings settings) {
    final queueCount = snap != null ? (snap['queued'] as int? ?? 0) : 0;
    final status = snap != null ? (snap['status'] as String? ?? 'noFix') : 'noFix';
    final synced = settings.pairingCode != null;
    final speedKmh = hasFix ? ((snap?['speed_kmh'] as num?) ?? 0).toDouble() : 0.0;
    final distNextKm = ((snap?['distance_to_next_km'] as num?) ?? 0).toDouble();
    final etaMin = speedKmh > 2 && distNextKm > 0 ? distNextKm / speedKmh * 60 : 0.0;

    return Container(
      color: const Color(0xFF050505),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(l.pkLabel,
                    style: TextStyle(
                        fontSize: 11, color: Colors.grey.shade500)),
                Text(
                  hasFix
                      ? (snap?['pk_formatted'] as String? ?? l.dataUnknown)
                      : l.waitingGps,
                  style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace',
                      color: CorridorPainter.neonGreen,
                      shadows: [
                        Shadow(
                            color: CorridorPainter.neonGreen,
                            blurRadius: 12),
                      ]),
                ),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _statusColor(status).withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: _statusColor(status), width: 1),
                ),
                child: Text(_statusText(status, l),
                    style: TextStyle(
                        color: _statusColor(status), fontSize: 12)),
              ),
              const SizedBox(height: 6),
              Text(
                '${speedKmh.toStringAsFixed(0)} km/h',
                style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'monospace',
                    color: CorridorPainter.neonRed,
                    shadows: [
                      Shadow(color: CorridorPainter.neonRed, blurRadius: 10),
                    ]),
              ),
            ]),
          ]),
          const SizedBox(height: 6),
          Text(
            hasFix
                ? '${_directionText(snap?['direction'] as String? ?? 'stopped', l)}'
                    ' | ${l.nextStation}: ${_stationName(snap)} '
                    '(${l.distanceToNext(distNextKm.toStringAsFixed(1))})'
                    '${etaMin > 0 ? ' · ${l.etaToNext} ${l.etaMinutes(etaMin.round())}' : ''}'
                : '${l.accuracy}: ${((snap?['accuracy_m'] as num?) ?? 0).toStringAsFixed(0)} m',
            style: const TextStyle(fontSize: 12, color: Colors.white70),
          ),
          const SizedBox(height: 2),
          Text(
            !synced && queueCount == 0
                ? l.syncDisabled
                : queueCount > 0
                    ? l.queuedPackets(queueCount)
                    : l.syncActive,
            style: TextStyle(
                fontSize: 11, color: Colors.grey.shade600),
          ),
        ]),
      ),
    );
  }

  String _stationName(Map<String, dynamic>? snap) {
    if (snap == null) return '–';
    final ar = snap['next_station_ar'] as String? ?? '';
    final fr = snap['next_station'] as String? ?? '';
    if (ar.isNotEmpty && fr.isNotEmpty) return '$fr / $ar';
    return fr.isEmpty ? '–' : fr;
  }
}
