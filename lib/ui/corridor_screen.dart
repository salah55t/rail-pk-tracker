// ignore_for_file: deprecated_member_use

/// Main screen: full-line neon corridor view on a black background with the
/// live train as a red dot, station names along the line, and a dark HUD
/// showing PK, speed and the ETA to the next station. Position/broadcast
/// updates follow the configured cadence (default: every 20 s).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../models/corridor.dart';
import '../providers/providers.dart';
import '../services/settings_service.dart';
import 'corridor_painter.dart';
import 'pairing_screen.dart';
import 'settings_screen.dart';
import 'zoomable_corridor.dart';

class CorridorScreen extends ConsumerStatefulWidget {
  const CorridorScreen({super.key});

  @override
  ConsumerState<CorridorScreen> createState() => _CorridorScreenState();
}

class _CorridorScreenState extends ConsumerState<CorridorScreen> {
  bool _tracking = false;
  bool _starting = false;

  /// Strip view: auto-rotate the corridor along the screen's long axis so
  /// the 334 km line fills the screen and PK increases downward. Toggleable
  /// from the app bar; false gives the classic north-up view.
  bool _stripView = true;

  static const _permChannel =
      MethodChannel('dz.railpk.rail_pk_tracker/permissions');

  /// Ask Android 13+ for the POST_NOTIFICATIONS permission so the tracking
  /// notification is visible. Never throws or hangs; returns true when granted
  /// or not needed (older Android versions).
  Future<bool> _requestNotificationPermission() async {
    try {
      final r = await _permChannel
          .invokeMethod<bool>('requestNotifications')
          .timeout(const Duration(seconds: 8), onTimeout: () => true);
      return r ?? true;
    } catch (_) {
      return true; // never block tracking on this
    }
  }

  /// Ensures FINE location is granted. The background-location upgrade is
  /// handled by sending the user to App info (requesting it in-place from a
  /// second requestPermission() call is unreliable on Android 11+ and can
  /// hang some OEM builds).
  Future<bool> _ensurePermissions() async {
    LocationPermission perm;
    try {
      perm = await Geolocator.checkPermission();
    } catch (_) {
      return false;
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.unableToDetermine) {
      try {
        perm = await Geolocator.requestPermission();
      } catch (_) {
        return false;
      }
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      return false;
    }
    // Guidance only: if background access is missing, point to App info but
    // still allow tracking to start (fine location covers on-screen use).
    if (perm == LocationPermission.whileInUse && mounted) {
      final l = AppLocalizations.of(context)!;
      final goOn = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          backgroundColor: const Color(0xFF101010),
          title: Text(l.permissionNeeded),
          content: Text(l.allowAllTheTime),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.cancel)),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.openSettings)),
          ],
        ),
      );
      if (goOn == true) {
        await Geolocator.openAppSettings();
      }
    }
    return true;
  }

  Future<void> _toggleTracking() async {
    if (_starting) return;
    final controller = ref.read(trackingControllerProvider);
    final l = AppLocalizations.of(context)!;
    if (_tracking) {
      try {
        await controller.stop();
      } catch (_) {}
      if (mounted) setState(() => _tracking = false);
      return;
    }
    if (mounted) setState(() => _starting = true);
    try {
      final ok = await _ensurePermissions();
      if (!ok) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(l.permissionNeeded)));
        }
        return;
      }
      // Android 13+: the FGS notification needs POST_NOTIFICATIONS granted.
      await _requestNotificationPermission();
      // Start the engine (main isolate + geolocator's own location FGS); any
      // plugin/OS failure surfaces as a message instead of a crash.
      final err = await controller.start();
      if (!mounted) return;
      if (err == null) {
        setState(() => _tracking = true);
      } else {
        setState(() => _tracking = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(err == 'permission_denied'
                ? l.permissionNeeded
                : l.startFailed(err)),
            backgroundColor: CorridorPainter.neonRed));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(l.startFailed(e.toString())),
            backgroundColor: CorridorPainter.neonRed));
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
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
            icon: Icon(Icons.screen_rotation,
                color: _stripView
                    ? CorridorPainter.neonGreen
                    : Colors.white70),
            tooltip: _stripView ? l.viewNorthUp : l.viewStrip,
            onPressed: () => setState(() => _stripView = !_stripView),
          ),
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
        icon: _starting
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2))
            : Icon(_tracking ? Icons.stop : Icons.play_arrow),
        label: Text(_tracking ? l.stopTracking : l.startTracking),
        onPressed: _starting ? null : _toggleTracking,
      ),
    );
  }

  Widget _buildCorridorView(
      CorridorData corridor, Map<String, dynamic>? snap, bool hasFix) {
    final trains = <TrainDot>[];
    if (hasFix && snap != null) {
      final status = (snap['status'] as String?) ?? 'noFix';
      // Trust chain: only a snapped/estimated/stopped result may draw the
      // red train dot ON the line. An off-track / low-accuracy fix renders
      // as the blue "you are here" marker at the RAW position instead —
      // this kills the old fake "PK 0/1" flash at the corridor start.
      final trusted = status == 'onTrack' ||
          status == 'estimated' ||
          status == 'stopped';
      trains.add(TrainDot(
        pkM: (snap['pk_m'] as num?)?.toDouble() ?? 0,
        rawLat: snap['raw_lat'] as double?,
        rawLon: snap['raw_lon'] as double?,
        accuracyM: (snap['accuracy_m'] as num?)?.toDouble(),
        // PK label next to the dot only when trusted: an off-track fix has
        // no valid PK on the line.
        label: trusted ? ((snap['pk_formatted'] as String?) ?? '') : '',
        trusted: trusted,
        // The dashed connector toward the nearest rail point is drawn only
        // for a real off-track snap (nearest chainage is meaningful).
        hasAnchor: trusted || status == 'offTrack',
      ));
    }
    // precompute station labels (must not look up inherited widgets during
    // the paint phase)
    final labels = {for (final s in corridor.stations) s: _labelFor(s)};
    return ZoomableCorridorView(
      corridor: corridor,
      trains: trains,
      stationLabel: (s) => labels[s] ?? s.name,
      rotateToFit: _stripView,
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
    final offTrack = status == 'offTrack';
    final synced = settings.pairingCode != null;
    final speedKmh = hasFix ? ((snap?['speed_kmh'] as num?) ?? 0).toDouble() : 0.0;
    final distNextKm = ((snap?['distance_to_next_km'] as num?) ?? 0).toDouble();
    final etaMin = speedKmh > 2 && distNextKm > 0 ? distNextKm / speedKmh * 60 : 0.0;
    final offsetKm =
        (((snap?['offset_m'] as num?) ?? 0).toDouble() / 1000).clamp(0.0, 9999.0);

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
                Text(
                  offTrack ? l.nearestPkLabel : l.pkLabel,
                  style: TextStyle(
                      fontSize: 11,
                      color: offTrack
                          ? Colors.blueGrey.shade300
                          : Colors.grey.shade500)),
                Text(
                  hasFix
                      ? (snap?['pk_formatted'] as String? ?? l.dataUnknown)
                      : l.waitingGps,
                  style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace',
                      // When off-track the big number is the NEAREST rail
                      // point (informational) — muted, no neon glow, so it
                      // can never be mistaken for a valid train PK.
                      color: offTrack
                          ? Colors.blueGrey.shade200
                          : CorridorPainter.neonGreen,
                      shadows: offTrack
                          ? const []
                          : const [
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
            !hasFix
                ? '${l.accuracy}: ${((snap?['accuracy_m'] as num?) ?? 0).toStringAsFixed(0)} m'
                : offTrack
                    // The raw GPS position IS shown on the canvas as the
                    // blue marker — even outside the rail.
                    ? l.offTrackNearest(offsetKm.toStringAsFixed(1))
                    : '${_directionText(snap?['direction'] as String? ?? 'stopped', l)}'
                        ' | ${l.nextStation}: ${_stationName(snap)} '
                        '(${l.distanceToNext(distNextKm.toStringAsFixed(1))})'
                        '${etaMin > 0 ? ' · ${l.etaToNext} ${l.etaMinutes(etaMin.round())}' : ''}',
            style: TextStyle(
                fontSize: 12,
                color: offTrack ? Colors.blueGrey.shade100 : Colors.white70),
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
