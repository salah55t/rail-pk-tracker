// ignore_for_file: deprecated_member_use

/// Main screen: full-line neon corridor view on a black background with the
/// live position dot, station names along the line, and a dark HUD showing
/// PK, speed and the ETA to the next station.
///
/// GPS is ALWAYS live at the max rate the receiver delivers (~1 Hz): the dot
/// updates on every fix, NEVER disappears (raw marker even off-rail, edge
/// clamp when off-canvas), fades pale while no update comes (staleness),
/// changes color with the GPS signal quality and pulses while fresh.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../models/corridor.dart';
import '../providers/providers.dart';
import '../services/arrival_alarm_service.dart';
import '../services/settings_service.dart';
import '../services/sync/rtdb_client.dart';
import '../services/track_recorder_service.dart';
import 'alarm_alert_page.dart';
import 'alarm_screen.dart';
import 'corridor_painter.dart';
import 'liquid_glass.dart';
import 'pairing_screen.dart';
import 'settings_screen.dart';
import 'status_panel.dart';
import 'zoomable_corridor.dart';

class CorridorScreen extends ConsumerStatefulWidget {
  const CorridorScreen({super.key});

  @override
  ConsumerState<CorridorScreen> createState() => _CorridorScreenState();
}

/// GPS dot visual state machine (recomputed every build + 2 Hz ticker),
/// modeled on OpenTracks' signal states (fix/bad/lost, 30 s lost window):
///  fresh  : fix younger than 5 s  — full color + live pulse ripple
///  stale  : 5–30 s since last fix — fade toward 0.35 + dashed ring
///  lost   : > 30 s without a fix  — gray, last known position only
typedef _GpsVisual = ({
  bool hasFix,
  Color color,
  double fade,
  bool fresh,
  bool stale,
  bool lost,
  double ageS,
  double accM,
});

class _CorridorScreenState extends ConsumerState<CorridorScreen> {
  bool _tracking = false;
  bool _starting = false;
  bool _alertOpen = false;

  /// v1.4.4: the live status strip is HIDDEN by default and unfolds
  /// downward (vertical slide) from a small pill button pinned to the
  /// right edge — tap again to fold it back up.
  bool _stripOpen = false;

  /// v1.4.9: the trip-info panel starts COLLAPSED to a one-line glass pill
  /// (next station · ETA) so the map stays clear; tapping the pill unfolds
  /// the full current/next/ETA card, tapping the card folds it back.
  bool _stationPanelOpen = false;

  /// v1.4.4: bundled Firebase config, loaded once — lets the HUD sync line
  /// tell "keys really missing" apart from "pairing code missing".
  FirebaseConfig? _fbCfg;

  /// v1.3.8 "pro map": programmatic camera handle (fly to a reference
  /// point from the management sheet).
  final MapViewController _mapCtrl = MapViewController();

  /// v1.3.7: tracking auto-starts on every app open (permissions are
  /// requested first). Guarded so a hot-restart/rebuild never re-triggers it.
  bool _autoStartDone = false;
  Timer? _uiTicker;

  /// 2 Hz staleness ticker: keeps the GPS dot fade, the signal chip and the
  /// last-update age live even when no new fix arrives (OpenTracks-style
  /// 30 s signal-lost window). Cheap: one setState, painter repaints twice
  /// a second at most.
  @override
  void initState() {
    super.initState();
    _uiTicker = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
    // v1.3.7: the app starts working DIRECTLY when opened — request every
    // needed permission and launch tracking without waiting for a tap.
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoStartTracking());
    // v1.4.4: load the bundled Firebase config once for the sync line.
    unawaited(_loadFbCfg());
  }

  @override
  void dispose() {
    _uiTicker?.cancel();
    super.dispose();
  }

  /// v1.4.4: read the bundled firebase_config.json once. The HUD sync line
  /// then distinguishes three honest states: keys missing (red) / pairing
  /// code missing (amber) / sync active (green).
  Future<void> _loadFbCfg() async {
    final c = await FirebaseConfig.load();
    if (mounted) setState(() => _fbCfg = c);
  }

  /// Strip view: auto-rotate the corridor along the screen's long axis so
  /// the 334 km line fills the screen and PK increases downward. Toggleable
  /// from the app bar; false gives the classic north-up view.
  bool _stripView = true;

  static const _permChannel =
      MethodChannel('dz.railpk.rail_pk_tracker/permissions');

  /// v1.3.7: asks Android to exempt the app from battery optimization
  /// (whitelist) so the foreground service survives aggressive OEM battery
  /// savers (Algerian networks use heavily customized Android builds).
  /// The native side is a no-op when already exempt. Never blocks tracking.
  Future<void> _requestBatteryExemption() async {
    try {
      await _permChannel
          .invokeMethod('requestIgnoreBatteryOptimizations')
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // Non-fatal: tracking still works, just with the stock throttling.
    }
  }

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

  /// v1.3.7 auto-start: runs once per app launch, right after the first
  /// frame. Requests ALL permissions the app needs to operate (fine
  /// location, background location guidance, notifications, battery
  /// exemption) and then starts tracking. Any failure degrades to a silent
  /// return — the manual start button remains available.
  Future<void> _autoStartTracking() async {
    if (_autoStartDone || !mounted) return;
    _autoStartDone = true;
    // v1.4.0: arm the GPS keeper FIRST (before the permission dialog) —
    // if auto-start is refused the receiver still warms up and an
    // approximate position shows on the map. No-op once tracking runs.
    try {
      ref.read(trackingControllerProvider).startKeeper();
    } catch (_) {}
    try {
      final ok = await _ensurePermissions();
      if (!ok || !mounted) return;
      // Android 13+: the FGS notification needs POST_NOTIFICATIONS.
      await _requestNotificationPermission();
      final err = await ref.read(trackingControllerProvider).start();
      if (!mounted) return;
      if (err == null) {
        setState(() => _tracking = true);
        // Battery whitelist AFTER tracking is running (only until granted).
        unawaited(_requestBatteryExemption());
      } else {
        // v1.4.0: keep the receiver warm (and the approximate position
        // visible) even when auto-start is refused.
        try {
          ref.read(trackingControllerProvider).startKeeper();
        } catch (_) {}
        final l = AppLocalizations.of(context);
        if (l != null) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(err == 'permission_denied'
                  ? l.permissionNeeded
                  : l.autoStartFailed),
              backgroundColor: CorridorPainter.neonRed));
        }
      }
    } catch (e) {
      debugPrint('AUTO-START failed: $e');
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
        builder: (_) => Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: LiquidGlassDialog(
            child: Column(mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l.permissionNeeded,
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.bold,
                      fontSize: 16)),
              const SizedBox(height: 10),
              Text(l.allowAllTheTime,
                  style: TextStyle(
                      color: Colors.grey.shade300, fontSize: 13.5)),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(l.cancel)),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(l.openSettings)),
              ]),
            ]),
          ),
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
      // v1.4.5: stopping the trip also stops an active track recording —
      // the name dialog then lets the user keep or discard it.
      if (mounted && ref.read(trackRecorderProvider).isRecording) {
        await _toggleTrackRecording();
      }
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
    final alarmSvc = ref.watch(arrivalAlarmProvider);

    final snap = snapAsync.asData?.value;
    final gps = _gpsVisualState(snap);

    // Arrival alarm fired: open the full-screen alert exactly once per
    // event (the page itself stops the ringer on close).
    ref.listen(arrivalAlarmProvider, (prev, next) {
      if (next.pendingEvent != null && !_alertOpen) {
        _alertOpen = true;
        Navigator.of(context)
            .push(MaterialPageRoute(
                fullscreenDialog: true, builder: (_) => const AlarmAlertPage()))
            .whenComplete(() => _alertOpen = false);
      }
    });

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
            icon: Icon(Icons.alarm_on_rounded,
                color: alarmSvc.isArmed
                    ? CorridorPainter.neonGreen
                    : Colors.white70),
            tooltip: l.alarm,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const AlarmScreen())),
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
            data: (corridor) => _buildCorridorView(corridor, snap, gps),
          )),
          _buildHud(l, snap, gps, settings, alarmSvc),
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

  /// GPS dot visual state machine (recomputed every build + 2 Hz ticker),
  /// modeled on OpenTracks' signal states (fix/bad/lost, 30 s lost window):
  ///  fresh  : fix younger than 5 s  — full color + live pulse ripple
  ///  stale  : 5–30 s since last fix — fade toward 0.35 + dashed ring
  ///  lost   : > 30 s without a fix  — gray, last known position only
  _GpsVisual _gpsVisualState(Map<String, dynamic>? snap) {
    final hasFix = snap != null && (snap['raw_lat'] as double? ?? 0) != 0;
    final accM = hasFix ? ((snap['accuracy_m'] as num?) ?? 0).toDouble() : 0.0;
    final fixTs = hasFix ? ((snap['timestamp'] as num?) ?? 0).toInt() : 0;
    final ageS = fixTs > 0
        ? (DateTime.now().millisecondsSinceEpoch - fixTs) / 1000.0
        : double.infinity;
    final lost = hasFix && ageS > 30;
    final stale = hasFix && !lost && ageS > 5;
    final fresh = hasFix && !stale && !lost;
    final staleT = ((ageS - 5) / 25).clamp(0.0, 1.0).toDouble();
    final fade = stale ? 1.0 - 0.65 * staleT : (lost ? 0.35 : 1.0);
    final color = !hasFix || lost
        ? const Color(0xFF9E9E9E)
        : CorridorPainter.signalColor(accM);
    return (
      hasFix: hasFix,
      color: color,
      fade: fade,
      fresh: fresh,
      stale: stale,
      lost: lost,
      ageS: ageS,
      accM: accM,
    );
  }

  String _signalLabel(_GpsVisual g, AppLocalizations l, {bool approx = false}) {
    if (!g.hasFix) {
      // v1.4.0: while acquiring, an approximate keeper position (network
      // fix) means the app is NOT blind — say so instead of a bare
      // "acquiring".
      if (approx) return l.approxLocation;
      return _tracking ? l.gpsAcquiring : l.waitingGps;
    }
    if (g.lost) return l.gpsLost;
    if (g.stale) return l.gpsStale;
    if (g.accM <= 10) return l.gpsSignalExcellent;
    if (g.accM <= 25) return l.gpsSignalGood;
    if (g.accM <= 60) return l.gpsSignalFair;
    return l.gpsSignalPoor;
  }

  Widget _buildCorridorView(CorridorData corridor,
      Map<String, dynamic>? snap, _GpsVisual gps) {
    final trains = <TrainDot>[];
    // v1.4.0: approximate keeper position — drawn as a muted dot while no
    // real GPS fix exists yet, so the app shows SOMETHING during the
    // acquisition window instead of an empty corridor. No PK label, never
    // trusted, no anchor: purely informational.
    final approxLat = (snap?['approx_lat'] as num?)?.toDouble() ?? 0.0;
    if (!gps.hasFix && approxLat != 0 && snap != null) {
      trains.add(TrainDot(
        pkM: 0,
        rawLat: approxLat,
        rawLon: (snap['approx_lon'] as num?)?.toDouble(),
        accuracyM: (snap['approx_acc_m'] as num?)?.toDouble(),
        label: '',
        trusted: false,
        hasAnchor: false,
        color: Colors.blueGrey.shade300,
        opacity: 0.75,
        fresh: false,
        stale: false,
        direction: 'stopped',
        headingDeg: null,
      ));
    }
    if (gps.hasFix && snap != null) {
      final status = (snap['status'] as String?) ?? 'noFix';
      // Trust chain: only a snapped/estimated/stopped result may display a
      // PK label + rail anchor. An off-track / low-accuracy fix renders as
      // the "you are here" marker at the RAW position instead — this kills
      // the old fake "PK 0/1" flash at the corridor start. Either way the
      // MAIN marker sits at the exact raw GPS position.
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
        // Signal-aware rendering: quality color, staleness fade, live pulse.
        // The dot NEVER disappears — even off-rail / off-canvas.
        color: gps.color,
        opacity: gps.fade,
        fresh: gps.fresh,
        stale: gps.stale,
        // Smoothed travel direction (eastbound/westbound/stopped) — draws
        // the heading arrow ahead of the dot while the train is moving.
        direction: (snap['direction'] as String?) ?? 'stopped',
        // Compass-smooth movement heading (deg from north) — rotates the
        // location marker with the real direction of travel.
        headingDeg: (snap['headingDeg'] as num?)?.toDouble(),
      ));
    }
    // precompute station labels (must not look up inherited widgets during
    // the paint phase)
    final labels = {for (final s in corridor.stations) s: _labelFor(s)};
    final l = AppLocalizations.of(context)!;
    // v1.3.8 "pro map": live reference points + movement heading for the
    // train-up orientation mode.
    final waypoints = ref.watch(waypointsProvider).points;
    final trainHeadingDeg = (snap?['headingDeg'] as num?)?.toDouble();
    // v1.4.5: GPS track recorder (recorded trips drawn over the map).
    final recorder = ref.watch(trackRecorderProvider);
    final mapTracks = recorder.mapTracks;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Layer 1 — background branding: the app's red-neon logo centered
        // on the canvas (same artwork as the launcher icon, dimmed to a
        // watermark) + a code-style "// coded by ferkous salah" credit
        // pinned to the bottom. Both non-interactive: gestures pass
        // through to the corridor canvas beneath.
        IgnorePointer(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(child: _logoWatermark()),
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: _creditWatermark(),
                ),
              ),
            ],
          ),
        ),
        // Layer 2 — the live zoomable/rotatable corridor canvas.
        ZoomableCorridorView(
          corridor: corridor,
          trains: trains,
          stationLabel: (s) => labels[s] ?? s.name,
          rotateToFit: _stripView,
          waypoints: waypoints,
          trainHeadingDeg: trainHeadingDeg,
          onAddWaypoint: _showAddPointDialog,
          onManageWaypoints: _showWaypointsSheet,
          controller: _mapCtrl,
          tracks: mapTracks,
          recording: recorder.isRecording,
          onToggleRecording: _toggleTrackRecording,
          onManageTracks: _showTracksSheet,
        ),
        // Layer 2.5 — v1.4.5: live REC chip (bottom centre, just above the
        // HUD — never over the top-left station panel) while a track is being
        // recorded: elapsed time + distance, tap to stop & save.
        Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: _recordingChip(recorder),
          ),
        ),
        // Layer 3 — TOP-LEFT trip info (v1.4.9): COLLAPSED by default to a
        // small glass pill (next station · ETA) so the map keeps almost its
        // whole surface visible and interactive; tap unfolds the full
        // current/next/ETA card, tap again folds it back.
        Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 8, top: 8),
            child: _tripInfo(corridor, snap, gps, l),
          ),
        ),
      ],
    );
  }

  /// Faded app logo in the middle of the corridor view: the red neon train
  /// roundel (assets/app_logo.png — the same artwork as the launcher icon).
  /// v1.4.9: dimmed further (0.50 → 0.22 opacity, smaller halo) so the
  /// watermark never fights with the live map content for attention.
  Widget _logoWatermark() {
    final red = CorridorPainter.neonRed;
    return Opacity(
      opacity: 0.22,
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
                color: red.withValues(alpha: 0.10),
                blurRadius: 60,
                spreadRadius: 4),
          ],
        ),
        child: Image.asset('assets/app_logo.png',
            width: 150, height: 150, fit: BoxFit.contain),
      ),
    );
  }

  /// Small red-neon CODE-STYLE credit pinned to the bottom of the corridor
  /// view — "// coded by ferkous salah" (v1.4.4: corrected spelling +
  /// monospace terminal look, locale-independent like real code).
  Widget _creditWatermark() {
    final red = CorridorPainter.neonRed;
    final l = AppLocalizations.of(context)!;
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        l.programmedBy,
        textAlign: TextAlign.center,
        maxLines: 1,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          fontFamily: 'monospace',
          letterSpacing: 0.8,
          // Faint core + layered red glow = a dimmed neon signature.
          color: red.withValues(alpha: 0.40),
          shadows: [
            Shadow(color: red.withValues(alpha: 0.50), blurRadius: 12),
            Shadow(color: red.withValues(alpha: 0.28), blurRadius: 34),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------
  // v1.4.9 — collapsible trip info (top-left over the map)
  //
  // The old always-open panel covered a big chunk of the map; it now
  // starts collapsed to a one-line glass pill (next station · ETA, or the
  // GPS waiting state) and unfolds on tap to the full current/next/ETA
  // card. Tapping the card (anywhere on it) folds it back. The collapsed
  // pill is the only tap target over the map — everything else passes
  // gestures through to the corridor canvas.
  // ------------------------------------------------------------------

  /// Direction-aware next station + its ETA/distance string, shared by the
  /// collapsed pill and the expanded card.
  (Station?, String) _nextAndEta(CorridorData corridor,
      Map<String, dynamic>? snap, AppLocalizations l) {
    final pk = (snap?['pk_m'] as num?)?.toDouble();
    Station? next;
    String eta = '–';
    if (snap != null && pk != null) {
      final westbound =
          (snap['direction'] as String? ?? 'stopped') == 'westbound';
      next = westbound
          ? corridor.firstStationBefore(pk)
          : corridor.nextStationAfter(pk);
      if (next != null) {
        final speedKmh = ((snap['speed_kmh'] as num?) ?? 0).toDouble();
        final distKm = ((next.pkM - pk).abs()) / 1000.0;
        final distStr = distKm < 0.1
            ? distKm.toStringAsFixed(2)
            : distKm.toStringAsFixed(1);
        if (speedKmh > 2) {
          final min = distKm / speedKmh * 60;
          eta = min < 60
              ? l.etaMinutes(min.round())
              : l.etaHoursMinutes(min ~/ 60, (min % 60).round());
        } else {
          eta = l.distanceToNext(distStr);
        }
      }
    }
    return (next, eta);
  }

  /// Localized station name (Arabic name when available).
  String _stName(Station? s) {
    if (s == null) return AppLocalizations.of(context)!.dataUnknown;
    final ar = Localizations.localeOf(context).languageCode == 'ar';
    return ar ? (s.nameAr.isNotEmpty ? s.nameAr : s.name) : s.name;
  }

  /// Animated switch between the collapsed pill and the expanded card.
  Widget _tripInfo(CorridorData corridor, Map<String, dynamic>? snap,
      _GpsVisual gps, AppLocalizations l) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: AlignmentDirectional.topStart,
      child: _stationPanelOpen
          ? _tripCard(corridor, snap, gps, l)
          : _tripPill(corridor, snap, gps, l),
    );
  }

  /// Collapsed: one glass line — next station · ETA (or the GPS waiting
  /// state). Tap to unfold the full card.
  Widget _tripPill(CorridorData corridor, Map<String, dynamic>? snap,
      _GpsVisual gps, AppLocalizations l) {
    final red = CorridorPainter.neonRed;
    String text;
    Color textColor;
    if (!gps.hasFix) {
      text = l.waitingGps;
      textColor = Colors.grey.shade400;
    } else {
      final (next, eta) = _nextAndEta(corridor, snap, l);
      text = '${l.nextStation}: ${_stName(next)} · $eta';
      textColor = Colors.white;
    }
    return LiquidGlassPill(
      tint: const Color(0xFF2A0A0A),
      radius: 16,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      onTap: () => setState(() => _stationPanelOpen = true),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 230),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.flag_outlined, size: 14, color: red),
          const SizedBox(width: 6),
          Flexible(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: textColor)),
          ),
          const SizedBox(width: 4),
          const Icon(Icons.expand_more, size: 15, color: Colors.white38),
        ]),
      ),
    );
  }

  /// Expanded: the full current/next/ETA card. Tapping it anywhere folds
  /// it back to the pill.
  Widget _tripCard(CorridorData corridor, Map<String, dynamic>? snap,
      _GpsVisual gps, AppLocalizations l) {
    final red = CorridorPainter.neonRed;
    final hasFix = gps.hasFix;
    final pk = (snap?['pk_m'] as num?)?.toDouble();
    final cur = hasFix && pk != null ? _nearestStation(corridor, pk) : null;
    final (next, eta) = _nextAndEta(corridor, snap, l);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 200),
      // v1.4.6: liquid glass — the station panel frosts the map behind it.
      child: LiquidGlassPanel(
        radius: 12,
        blur: 12,
        tint: const Color(0xFF2A0A0A),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        border: Border.all(color: red.withValues(alpha: 0.45), width: 1),
        shadows: [
          BoxShadow(color: red.withValues(alpha: 0.22), blurRadius: 18),
        ],
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _stationPanelOpen = false),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.expand_less, size: 16, color: Colors.white38),
              const SizedBox(height: 2),
              _panelRow(l.currentStation, _stName(cur), Colors.white),
              const SizedBox(height: 8),
              _panelRow(
                  l.nextStation, _stName(next), CorridorPainter.neonGreen),
              const SizedBox(height: 8),
              _panelRow(l.etaEstimate, eta, red),
            ],
          ),
        ),
      ),
    );
  }

  Widget _panelRow(String label, String value, Color valueColor) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(fontSize: 10, color: Colors.grey.shade500)),
        const SizedBox(height: 2),
        Text(
          value,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
              fontSize: 15, fontWeight: FontWeight.bold, color: valueColor),
        ),
      ],
    );
  }

  /// Nearest station by chainage — the "where am I now" answer: exactly the
  /// station when parked there, the closer one while between stations.
  Station? _nearestStation(CorridorData corridor, double pk) {
    Station? best;
    var bestD = double.infinity;
    for (final s in corridor.stations) {
      final d = (s.pkM - pk).abs();
      if (d < bestD) {
        bestD = d;
        best = s;
      }
    }
    return best;
  }

  String _labelFor(Station s) {
    final code = Localizations.localeOf(context).languageCode;
    if (code == 'ar') return s.nameAr.isNotEmpty ? s.nameAr : s.name;
    return s.name;
  }

  // ------------------------------------------------------------------
  // v1.3.8 "pro map" — reference points (long-press pins, even off-rail)
  // ------------------------------------------------------------------

  /// Long-press on the map dropped a pin at (lat, lon): asks for a name and
  /// saves it (offline SharedPreferences). Empty name -> nothing saved.
  /// v1.4.6: liquid-glass dialog (frosted map behind).
  Future<void> _showAddPointDialog(double lat, double lon) async {
    final l = AppLocalizations.of(context)!;
    final ctl = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: LiquidGlassDialog(
          child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.addRefPoint,
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16)),
            const SizedBox(height: 10),
            TextField(
              controller: ctl,
              autofocus: true,
              maxLength: 40,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: l.refPointName,
                hintStyle: TextStyle(color: Colors.grey.shade600),
                counterStyle:
                    TextStyle(color: Colors.grey.shade600, fontSize: 10),
                prefixIcon: const Icon(Icons.place,
                    color: Color(0xFFFFC107), size: 20),
              ),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                '${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}',
                style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: Colors.white54),
              ),
            ),
            const SizedBox(height: 14),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(l.cancel)),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(l.save)),
            ]),
          ]),
        ),
      ),
    );
    if (saved != true) return;
    final name = ctl.text.trim();
    if (name.isEmpty) return;
    final wp = ref.read(waypointsProvider.notifier).add(name, lat, lon);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(wp != null ? l.refPointSaved : l.refPointLimit)));
  }

  /// Reference-points management sheet: distance from the live position,
  /// fly-to and delete for every saved pin. v1.4.6: liquid-glass sheet.
  Future<void> _showWaypointsSheet() async {
    final l = AppLocalizations.of(context)!;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (ctx) {
        // Consumer: the sheet rebuilds live when a point is deleted/added.
        return LiquidGlassSheet(
          child: Consumer(builder: (ctx, sheetRef, _) {
          final wps = sheetRef.watch(waypointsProvider).points;
          final snap = sheetRef.watch(snapStateProvider).asData?.value;
          final fixLat = snap?['raw_lat'] as double?;
          final fixLon = snap?['raw_lon'] as double?;
          return SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Row(children: [
                  const Icon(Icons.place, color: Color(0xFFFFC107), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(l.refPoints,
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold))),
                  Text('${wps.length}',
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey.shade500)),
                ]),
              ),
              const Divider(height: 1, color: Colors.white12),
              if (wps.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(l.refPointsEmpty,
                      textAlign: TextAlign.center,
                      style:
                          TextStyle(fontSize: 13, color: Colors.grey.shade500)),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemCount: wps.length,
                    itemBuilder: (ctx, i) {
                      final w = wps[i];
                      final hasFix = fixLat != null && fixLon != null;
                      final km = hasFix
                          ? w.distanceToM(fixLat, fixLon) / 1000.0
                          : null;
                      final kmStr = km == null
                          ? null
                          : (km < 0.1
                              ? km.toStringAsFixed(2)
                              : km.toStringAsFixed(1));
                      return ListTile(
                        leading: const Icon(Icons.place,
                            color: Color(0xFFFFC107), size: 22),
                        title: Text(w.name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${w.lat.toStringAsFixed(5)}, ${w.lon.toStringAsFixed(5)}'
                          '${kmStr != null ? ' · ${l.refPointDistance(kmStr)}' : ''}',
                          style: const TextStyle(
                              fontSize: 11,
                              fontFamily: 'monospace',
                              color: Colors.white54),
                        ),
                        trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: l.goToPoint,
                                icon: const Icon(Icons.near_me,
                                    color: CorridorPainter.youBlue, size: 20),
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  _mapCtrl.centerOnLatLng(w.lat, w.lon,
                                      zoom: 12);
                                },
                              ),
                              IconButton(
                                tooltip: l.deletePoint,
                                icon: const Icon(Icons.delete_outline,
                                    color: CorridorPainter.neonRed, size: 20),
                                onPressed: () {
                                  sheetRef
                                      .read(waypointsProvider.notifier)
                                      .remove(w.id);
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                            content:
                                                Text(l.refPointDeleted)));
                                  }
                                },
                              ),
                            ]),
                      );
                    },
                  ),
                ),
            ]),
          );
        }),
        );
      },
    );
  }


  // ------------------------------------------------------------------
  // v1.4.5 — GPS track recorder (record a trip, draw it over the map)
  // ------------------------------------------------------------------

  /// Starts or stops a track recording. Starting while the GPS engine is off
  /// also starts tracking (one tap = ready to record); stopping asks for an
  /// optional name and stores the trip on disk.
  Future<void> _toggleTrackRecording() async {
    final rec = ref.read(trackRecorderProvider.notifier);
    final l = AppLocalizations.of(context)!;
    if (rec.isRecording) {
      final saved = await rec.stop();
      if (!mounted) return;
      if (saved == null) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l.trackTooShort)));
        return;
      }
      await _showTrackNameDialog(saved);
      return;
    }
    if (!_tracking) {
      await _toggleTracking();
      if (!mounted || !_tracking) return; // permission refused / start failed
    }
    rec.start();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l.trackRecordingStarted)));
  }

  /// Asks for an optional track name right after the recording stops; the
  /// trip is already on disk at this point, cancelling simply deletes it.
  /// v1.4.6: liquid-glass dialog.
  Future<void> _showTrackNameDialog(SavedTrack t) async {
    final l = AppLocalizations.of(context)!;
    final ctl = TextEditingController();
    final km = t.distanceM / 1000.0;
    final kmStr = km < 1 ? km.toStringAsFixed(2) : km.toStringAsFixed(1);
    final keep = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: LiquidGlassDialog(
          child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.trackSaved,
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 16)),
            const SizedBox(height: 10),
            TextField(
              controller: ctl,
              autofocus: true,
              maxLength: 40,
              style: const TextStyle(color: Colors.white),
              decoration: InputDecoration(
                hintText: l.trackName,
                hintStyle: TextStyle(color: Colors.grey.shade600),
                counterStyle:
                    TextStyle(color: Colors.grey.shade600, fontSize: 10),
                prefixIcon: const Icon(Icons.timeline,
                    color: Color(0xFF00E5FF), size: 20),
              ),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                l.trackStats(kmStr, _fmtDuration(t.duration), t.points.length),
                style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: Colors.white54),
              ),
            ),
            const SizedBox(height: 14),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(l.cancel)),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(l.save)),
            ]),
          ]),
        ),
      ),
    );
    if (!mounted) return;
    final rec = ref.read(trackRecorderProvider.notifier);
    if (keep != true) {
      await rec.delete(t.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l.trackDiscarded)));
      }
      return;
    }
    await rec.rename(t.id, ctl.text);
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l.trackSaved)));
    }
  }

  /// Top-centre REC chip while recording: pulsing red dot + elapsed time +
  /// distance; tapping it stops and saves the trip. v1.4.6: liquid glass.
  Widget _recordingChip(TrackRecorderService rec) {
    if (!rec.isRecording) return const SizedBox.shrink();
    final elMs =
        DateTime.now().millisecondsSinceEpoch - rec.startedAtMs;
    final el = Duration(milliseconds: elMs < 0 ? 0 : elMs);
    final km = rec.liveDistanceM / 1000.0;
    final kmStr = km < 1 ? km.toStringAsFixed(2) : km.toStringAsFixed(1);
    final red = CorridorPainter.neonRed;
    return LiquidGlassPill(
      tint: const Color(0xFF2A0A0A),
      radius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      onTap: _toggleTrackRecording,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        _PulsingDot(color: red),
        const SizedBox(width: 7),
        Text('REC ${_fmtDuration(el)}',
            style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: Colors.white)),
        const SizedBox(width: 8),
        Text('$kmStr km',
            style: TextStyle(
                fontFamily: 'monospace', fontSize: 11, color: red)),
      ]),
    );
  }

  /// Saved-tracks sheet: name (or start date), distance · duration · points,
  /// visibility toggle, fly-to and delete. v1.4.6: liquid-glass sheet.
  Future<void> _showTracksSheet() async {
    final l = AppLocalizations.of(context)!;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      elevation: 0,
      builder: (ctx) {
        return LiquidGlassSheet(
          child: Consumer(builder: (ctx, sheetRef, _) {
          final rec = sheetRef.watch(trackRecorderProvider);
          final list = rec.tracks;
          return SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Row(children: [
                  const Icon(Icons.timeline,
                      color: Color(0xFF00E5FF), size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(l.tracks,
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold))),
                  Text('${list.length}',
                      style: TextStyle(
                          fontSize: 12, color: Colors.grey.shade500)),
                ]),
              ),
              const Divider(height: 1, color: Colors.white12),
              if (list.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(l.tracksEmpty,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 13, color: Colors.grey.shade500)),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    itemCount: list.length,
                    itemBuilder: (ctx, i) {
                      final t = list[i];
                      final km = t.distanceM / 1000.0;
                      final kmStr =
                          km < 1 ? km.toStringAsFixed(2) : km.toStringAsFixed(1);
                      final name = t.name.isNotEmpty
                          ? t.name
                          : _fmtTrackDate(t.startedAtMs);
                      return ListTile(
                        leading: Icon(Icons.timeline,
                            color: TrackRecorderService.colorOf(t.colorIndex),
                            size: 22),
                        title: Text(name,
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          l.trackStats(kmStr, _fmtDuration(t.duration),
                              t.points.length),
                          style: const TextStyle(
                              fontSize: 11,
                              fontFamily: 'monospace',
                              color: Colors.white54),
                        ),
                        trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: t.visible
                                    ? l.hideTrack
                                    : l.showTrack,
                                icon: Icon(
                                    t.visible
                                        ? Icons.visibility_outlined
                                        : Icons.visibility_off_outlined,
                                    color: t.visible
                                        ? Colors.white70
                                        : Colors.grey.shade700,
                                    size: 20),
                                onPressed: () => sheetRef
                                    .read(trackRecorderProvider.notifier)
                                    .setVisible(t.id, !t.visible),
                              ),
                              IconButton(
                                tooltip: l.goToPoint,
                                icon: const Icon(Icons.near_me,
                                    color: CorridorPainter.youBlue, size: 20),
                                onPressed: () {
                                  Navigator.pop(ctx);
                                  final p = t.points.first;
                                  _mapCtrl.centerOnLatLng(p.lat, p.lon,
                                      zoom: 12);
                                },
                              ),
                              IconButton(
                                tooltip: l.deleteTrack,
                                icon: const Icon(Icons.delete_outline,
                                    color: CorridorPainter.neonRed, size: 20),
                                onPressed: () {
                                  sheetRef
                                      .read(trackRecorderProvider.notifier)
                                      .delete(t.id);
                                  if (mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                            content:
                                                Text(l.trackDeleted)));
                                  }
                                },
                              ),
                            ]),
                      );
                    },
                  ),
                ),
            ]),
          );
        }),
        );
      },
    );
  }

  String _fmtDuration(Duration d) {
    final p = (int n) => n.toString().padLeft(2, '0');
    if (d.inHours > 0) return '${d.inHours}:${p(d.inMinutes % 60)}:${p(d.inSeconds % 60)}';
    return '${p(d.inMinutes)}:${p(d.inSeconds % 60)}';
  }

  String _fmtTrackDate(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final p = (int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${p(d.month)}-${p(d.day)} ${p(d.hour)}:${p(d.minute)}';
  }

  /// v1.4.4: small pill pinned to the RIGHT edge that folds/unfolds the
  /// status strip — the strip slides down vertically when opened.
  /// v1.4.6: liquid-glass pill.
  Widget _stripToggleButton(AppLocalizations l) {
    final c =
        _stripOpen ? CorridorPainter.neonGreen : Colors.grey.shade600;
    return LiquidGlassPill(
      radius: 14,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      onTap: () => setState(() => _stripOpen = !_stripOpen),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(
            _stripOpen
                ? Icons.visibility_off_outlined
                : Icons.query_stats,
            size: 13,
            color: c),
        const SizedBox(width: 5),
        Text(l.statusStrip,
            style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: c)),
        const SizedBox(width: 2),
        Icon(
            _stripOpen
                ? Icons.keyboard_arrow_up
                : Icons.keyboard_arrow_down,
            size: 15,
            color: c),
      ]),
    );
  }

  Widget _buildHud(AppLocalizations l, Map<String, dynamic>? snap,
      _GpsVisual gps, AppSettings settings, ArrivalAlarmService alarmSvc) {
    final hasFix = gps.hasFix;
    final queueCount = snap != null ? (snap['queued'] as int? ?? 0) : 0;
    final status = snap != null ? (snap['status'] as String? ?? 'noFix') : 'noFix';
    final offTrack = status == 'offTrack';
    final synced = settings.pairingCode != null;
    // v1.4.4: honest sync state — keys missing (red) vs pairing code
    // missing (amber) vs active (green). Old line blamed missing Firebase
    // keys even when they were bundled and only the pairing code was unset.
    final fbReady = _fbCfg?.configured ?? false;
    Color syncColor;
    String syncGlyph;
    String syncText;
    if (!fbReady) {
      syncColor = CorridorPainter.neonRed;
      syncGlyph = '✗';
      syncText = l.syncDisabled;
    } else if (!synced) {
      syncColor = const Color(0xFFFFAB00);
      syncGlyph = '!';
      syncText = l.syncNeedsPairing;
    } else if (queueCount > 0) {
      syncColor = const Color(0xFFFFAB00);
      syncGlyph = '~';
      syncText = l.queuedPackets(queueCount);
    } else {
      syncColor = CorridorPainter.neonGreen;
      syncGlyph = '✓';
      syncText = l.syncActive;
    }
    final speedKmh = hasFix ? ((snap?['speed_kmh'] as num?) ?? 0).toDouble() : 0.0;
    final distNextKm = ((snap?['distance_to_next_km'] as num?) ?? 0).toDouble();
    final etaMin = speedKmh > 2 && distNextKm > 0 ? distNextKm / speedKmh * 60 : 0.0;
    final offsetKm =
        (((snap?['offset_m'] as num?) ?? 0).toDouble() / 1000).clamp(0.0, 9999.0);

    // GPS signal chip: color = quality (fresh) / gray (stale-lost).
    final gpsColor = !hasFix
        ? (_tracking ? const Color(0xFFFFAB00) : Colors.grey.shade600)
        : (gps.stale || gps.lost ? Colors.grey.shade600 : gps.color);
    // v1.4.0: approximate keeper position available (only included in the
    // state while fresh, so presence == fresh).
    final approxAvailable =
        ((snap?['approx_lat'] as num?)?.toDouble() ?? 0.0) != 0.0;
    final gpsLabel = _signalLabel(gps, l, approx: approxAvailable);

    return Container(
      color: const Color(0xFF050505),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          // v1.4.4: status strip hidden by default — the pill button at
          // the right edge unfolds it DOWNWARD (vertical slide, ClipRect
          // + AnimatedAlign heightFactor). Data stays polled while folded
          // so opening shows live values instantly.
          Align(
            alignment: Alignment.centerRight,
            child: _stripToggleButton(l),
          ),
          ClipRect(
            child: AnimatedAlign(
              alignment: Alignment.topCenter,
              heightFactor: _stripOpen ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(height: 6),
                StatusPanel(
                  tracking: _tracking,
                  hasFix: gps.hasFix,
                  stale: gps.stale,
                  lost: gps.lost,
                  accM: gps.accM,
                ),
              ]),
            ),
          ),
          const SizedBox(height: 6),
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
          // Live GPS signal chip: colored dot + quality label + the age of
          // the last fix (the "is this position fresh?" answer at a glance).
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: gpsColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: gpsColor, width: 1),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: gpsColor,
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: gpsColor, blurRadius: 6)],
                  ),
                ),
                const SizedBox(width: 6),
                Text(gpsLabel,
                    style: TextStyle(color: gpsColor, fontSize: 11)),
              ]),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                hasFix && !gps.lost
                    ? '${l.lastUpdate}: ${l.secondsShort(gps.ageS.round())}'
                    : '',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ]),
          // v1.4.1: live acquisition banner while tracking runs without a
          // fix — elapsed time + REAL satellite counters + a contextual tip
          // chosen from those numbers (blocked sky vs A-GPS vs patience).
          if (!hasFix && _tracking) ...[
            const SizedBox(height: 6),
            _buildAcquisitionBanner(l, snap),
          ],
          const SizedBox(height: 6),
          Text(
            !hasFix
                ? '${l.accuracy}: ${gps.accM.toStringAsFixed(0)} m'
                : offTrack
                    // The raw GPS position IS shown on the canvas as the
                    // "you are here" marker — even outside the rail.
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
          // v1.4.6: armed arrival alarms — green line with the nearest
          // target + live distance; the [n] prefix tells how many are armed.
          if (alarmSvc.isArmed && alarmSvc.config != null) ...[
            const SizedBox(height: 2),
            Row(children: [
              const Icon(Icons.alarm_on,
                  size: 14, color: CorridorPainter.neonGreen),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  _armedHudText(alarmSvc, l),
                  style: const TextStyle(
                      fontSize: 11, color: CorridorPainter.neonGreen),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ]),
          ],
          // v1.4.4: code-console sync line — [glyph] + monospace message.
          Row(children: [
            Text('[$syncGlyph]',
                style: TextStyle(
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.bold,
                    color: syncColor)),
            const SizedBox(width: 5),
            Expanded(
              child: Text(syncText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10.5,
                      fontFamily: 'monospace',
                      letterSpacing: 0.3,
                      color: syncColor)),
            ),
          ]),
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

  /// v1.4.1: live acquisition banner — elapsed time + satellite counters
  /// (once the tracking service reported GNSS status) + a tip chosen from
  /// the REAL numbers: blocked sky (0-3 in view for >60 s) vs A-GPS
  /// waiting (in view but none used) vs plain cold-start patience.
  Widget _buildAcquisitionBanner(
      AppLocalizations l, Map<String, dynamic>? snap) {
    final elapsedS =
        ((snap?['acq_elapsed_s'] as num?)?.toDouble() ?? 0).round();
    final satsView = snap?['sats_in_view'] as int?;
    final satsUsed = snap?['sats_used'] as int?;
    String tip = l.acqTipCold;
    if (elapsedS >= 60 && satsView != null && satsView <= 3) {
      tip = l.acqTipPoorSky;
    } else if (elapsedS >= 60 &&
        satsView != null &&
        satsView >= 4 &&
        (satsUsed ?? 0) == 0) {
      tip = l.acqTipAgps;
    }
    final satsTxt = (satsView != null && satsView >= 0)
        ? '  ·  ${l.acqSats('$satsView/${satsUsed ?? 0}')}'
        : '';
    final accent = Colors.orange.shade600;
    // v1.4.6: liquid-glass acquisition banner.
    return LiquidGlassPanel(
      radius: 10,
      blur: 12,
      tint: const Color(0xFF2A1C05),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      border: Border.all(color: accent.withValues(alpha: 0.55), width: 1),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation(accent))),
          const SizedBox(width: 8),
          Expanded(
            child: Text('${l.acqSearching(elapsedS)}$satsTxt',
                style: TextStyle(
                    fontSize: 12,
                    color: accent,
                    fontWeight: FontWeight.w600),
                overflow: TextOverflow.ellipsis),
          ),
        ]),
        const SizedBox(height: 4),
        Text(tip, style: TextStyle(fontSize: 11, color: Colors.grey.shade400)),
      ]),
    );
  }

  /// One-line HUD summary of the armed alarms: how many armed + the NEAREST
  /// target + its live distance (v1.4.6 multi-alarm).
  String _armedHudText(ArrivalAlarmService svc, AppLocalizations l) {
    final cfg = svc.config!;
    final lang = Localizations.localeOf(context).languageCode;
    final label = (lang == 'ar' && cfg.stationNameAr.isNotEmpty)
        ? cfg.stationNameAr
        : (cfg.stationNameFr.isNotEmpty
            ? cfg.stationNameFr
            : cfg.stationNameAr);
    final n = svc.armedCount;
    final prefix = n > 1 ? '[$n] ' : '';
    final d = svc.distanceM;
    if (d == null) return '$prefix${l.alarmArmedFor(label)}';
    final km = d / 1000;
    final kmStr = km < 0.1 ? km.toStringAsFixed(2) : km.toStringAsFixed(1);
    return '$prefix${l.alarmArmedFor(label)} · ${l.alarmDistanceShort(kmStr)}';
  }
}

/// Pulsing record dot for the live REC chip (cheap: one 900 ms animation,
/// no repaint of the map canvas).
class _PulsingDot extends StatefulWidget {
  final Color color;
  const _PulsingDot({required this.color});

  @override
  State<_PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<_PulsingDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _c,
      builder: (_, __) => Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: widget.color.withValues(alpha: 0.45 + 0.55 * _c.value),
          boxShadow: [
            BoxShadow(
                color: widget.color.withValues(alpha: 0.75), blurRadius: 8),
          ],
        ),
      ),
    );
  }
}
