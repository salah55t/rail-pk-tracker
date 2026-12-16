// v1.4.2: compact live status panel on the main screen — four organized
// tiles in one neon strip, every tile color-coded:
//
//   إشارة GPS  → 4-bar signal meter (accuracy + avg C/N0 of used sats)
//   الأقمار    → satellites used / in view (from the GNSS receiver)
//   السرعة     → train speed in km/h while tracking
//   الشبكة     → Wi-Fi / mobile data / none + validated internet
//
// Data sources: the snap state stream (speed + accuracy + freshness), the
// tracking-service method channel (satellite counters + average C/N0) and
// the OS connectivity stack (network type + reachability), polled every
// 4 s. Everything is guarded: a failed poll only leaves the tile on "–",
// never throws, never blocks the UI.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'corridor_painter.dart';
import '../l10n/app_localizations.dart';
import '../providers/providers.dart';
import '../services/tracking_service_control.dart';

/// One status tile: small grey label on top, the live value in the middle,
/// a one-line subtitle under it. All text is FittedBox-scaled so a long
/// Arabic label can never overflow the ~80 px tile width.
class _Tile extends StatelessWidget {
  const _Tile({
    required this.label,
    required this.value,
    this.sub = '',
    this.valueColor,
  });

  final String label;
  final Widget value;
  final String sub;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 9.5,
                letterSpacing: 0.3,
                color: Colors.grey.shade500,
              ),
            ),
          ),
          const SizedBox(height: 4),
          // The live value itself (bars / numbers / icon+text).
          value,
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              sub,
              maxLines: 1,
              style: TextStyle(
                fontSize: 9.5,
                color: valueColor ?? Colors.grey.shade600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The 4-bar GPS signal meter (ascending bars, like the classic phone
/// signal icon). [level] 0..4 — bars below the level are dim.
class _SignalBars extends StatelessWidget {
  const _SignalBars({required this.level, required this.color});

  final int level;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 15,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 4; i++) ...[
            if (i > 0) const SizedBox(width: 2.5),
            Container(
              width: 5,
              height: 4.0 + i * 3.6,
              decoration: BoxDecoration(
                color: i < level
                    ? color
                    : Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(1.5),
                boxShadow: i < level && level >= 3
                    ? [BoxShadow(color: color.withValues(alpha: 0.55), blurRadius: 5)]
                    : null,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The full 4-tile panel strip.
class StatusPanel extends ConsumerStatefulWidget {
  const StatusPanel({
    super.key,
    required this.tracking,
    required this.hasFix,
    required this.stale,
    required this.lost,
    required this.accM,
  });

  final bool tracking;
  final bool hasFix;
  final bool stale;
  final bool lost;
  final double accM;

  @override
  ConsumerState<StatusPanel> createState() => _StatusPanelState();
}

class _StatusPanelState extends ConsumerState<StatusPanel> {
  Timer? _pollTimer;
  Map<String, dynamic>? _gnss;
  Map<String, dynamic>? _net;

  @override
  void initState() {
    super.initState();
    // First poll right away, then every 4 s. Both channels are guarded and
    // never throw; a failure just keeps the last known tile state.
    unawaited(_poll());
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      unawaited(_poll());
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _poll() async {
    try {
      final g = await TrackingServiceControl.gnssStatus();
      final n = await TrackingServiceControl.networkStatus();
      if (!mounted) return;
      setState(() {
        _gnss = g;
        _net = n;
      });
    } catch (_) {
      // Never let a poll failure reach the UI loop.
    }
  }

  // --- GPS signal gauge ----------------------------------------------------
  // Accuracy buckets mirror CorridorPainter.signalColor / the HUD chip;
  // the receiver's own average C/N0 (when known) lowers the level — RF
  // quality is the weakest link between geometry and signal.
  int _accBars(double acc) {
    if (acc <= 0) return 0;
    if (acc <= 10) return 4;
    if (acc <= 25) return 3;
    if (acc <= 60) return 2;
    return 1;
  }

  int _cn0Bars(double c) {
    if (c >= 30) return 4;
    if (c >= 25) return 3;
    if (c >= 20) return 2;
    return 1;
  }

  Color _levelColor(int level) {
    switch (level) {
      case 4:
        return const Color(0xFF00E5FF); // excellent (cyan)
      case 3:
        return const Color(0xFF00E676); // good (green)
      case 2:
        return const Color(0xFFFFAB00); // fair (amber)
      case 1:
        return const Color(0xFFFF5252); // poor (red)
      default:
        return const Color(0xFF9E9E9E); // unknown (gray)
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final snap = ref.watch(snapStateProvider).asData?.value;

    // --- tile 1: GPS signal ------------------------------------------------
    final avgCn0 = (_gnss?['avg_cn0'] as num?)?.toDouble() ?? -1.0;
    int level;
    Color sigColor;
    String sigLabel;
    if (!widget.hasFix) {
      level = 0;
      sigColor = widget.tracking
          ? const Color(0xFFFFAB00) // acquiring (amber)
          : const Color(0xFF9E9E9E);
      sigLabel = widget.tracking ? l.gpsAcquiring : l.waitingGps;
    } else if (widget.lost) {
      level = 0;
      sigColor = const Color(0xFF9E9E9E);
      sigLabel = l.gpsLost;
    } else {
      level = _accBars(widget.accM);
      if (avgCn0 > 0) level = math.min(level, _cn0Bars(avgCn0));
      if (widget.stale) {
        sigColor = const Color(0xFF9E9E9E);
        sigLabel = l.gpsStale;
      } else {
        sigColor = _levelColor(level);
        sigLabel = level >= 4
            ? l.gpsSignalExcellent
            : level == 3
                ? l.gpsSignalGood
                : level == 2
                    ? l.gpsSignalFair
                    : l.gpsSignalPoor;
      }
    }
    final accTxt = widget.hasFix && !widget.lost
        ? '±${widget.accM.toStringAsFixed(0)}m'
        : '';

    // --- tile 2: satellites --------------------------------------------------
    final sU = (snap?['sats_used'] as num?)?.toInt() ?? -1;
    final sV = (snap?['sats_in_view'] as num?)?.toInt() ?? -1;
    final gU = (_gnss?['used'] as num?)?.toInt() ?? -1;
    final gV = (_gnss?['view'] as num?)?.toInt() ?? -1;
    int? used;
    int? view;
    if (sU >= 0 && sV >= 0) {
      used = sU;
      view = sV;
    } else if (gU >= 0) {
      used = gU;
      view = gV >= 0 ? gV : null;
    }
    Color satsColor = Colors.grey.shade600;
    String satsSub;
    Widget satsValue;
    if (used == null) {
      satsSub = l.satsStandby;
      satsValue = Text('–',
          style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              fontFamily: 'monospace',
              color: Colors.grey.shade600));
    } else {
      satsColor = used >= 8
          ? CorridorPainter.neonGreen
          : used >= 4
              ? const Color(0xFFFFAB00)
              : const Color(0xFFFF5252);
      satsSub = l.satsUsedInView;
      satsValue = Text.rich(
        TextSpan(children: [
          TextSpan(
            text: '$used',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                fontFamily: 'monospace',
                color: satsColor),
          ),
          TextSpan(
            text: '/' + (view?.toString() ?? '?'),
            style: TextStyle(
                fontSize: 11,
                fontFamily: 'monospace',
                color: Colors.grey.shade500),
          ),
        ]),
      );
    }

    // --- tile 3: speed -------------------------------------------------------
    final speedKmh = widget.hasFix
        ? ((snap?['speed_kmh'] as num?) ?? 0).toDouble()
        : 0.0;
    final showSpeed = widget.hasFix && widget.tracking;
    final moving = speedKmh > 2;
    final speedColor = moving
        ? CorridorPainter.neonRed
        : Colors.grey.shade600;
    final speedValue = showSpeed
        ? Text.rich(
            TextSpan(children: [
              TextSpan(
                text: speedKmh.toStringAsFixed(0),
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'monospace',
                    color: speedColor),
              ),
              TextSpan(
                text: ' km/h',
                style: TextStyle(fontSize: 10, color: Colors.grey),
              ),
            ]),
          )
        : Text('–',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                fontFamily: 'monospace',
                color: Colors.grey.shade600));

    // --- tile 4: network -----------------------------------------------------
    final connected = (_net?['connected'] as bool?) ?? false;
    final hasInternet = (_net?['internet'] as bool?) ?? false;
    final type = (_net?['type'] as String?) ?? 'unknown';
    Color netColor;
    String netLabel;
    IconData netIcon;
    if (_net == null) {
      netColor = Colors.grey.shade600;
      netLabel = l.netChecking;
      netIcon = Icons.wifi_off_outlined;
    } else if (!connected) {
      netColor = CorridorPainter.neonRed;
      netLabel = l.netDisconnected;
      netIcon = Icons.wifi_off;
    } else if (!hasInternet) {
      netColor = const Color(0xFFFFAB00);
      netLabel = l.netNoInternet;
      netIcon = Icons.wifi_off_outlined;
    } else {
      netColor = CorridorPainter.neonGreen;
      switch (type) {
        case 'wifi':
          netLabel = l.netWifi;
          netIcon = Icons.wifi;
          break;
        case 'cellular':
          netLabel = l.netCellular;
          netIcon = Icons.signal_cellular_alt;
          break;
        case 'ethernet':
          netLabel = l.netEthernet;
          netIcon = Icons.settings_ethernet;
          break;
        default:
          netLabel = l.netOther;
          netIcon = Icons.language;
      }
    }
    final netValue = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(netIcon, size: 14, color: netColor),
        const SizedBox(width: 4),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              netLabel,
              maxLines: 1,
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: netColor),
            ),
          ),
        ),
      ],
    );

    Widget divider() => Container(
        width: 1,
        height: 34,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        color: Colors.white.withValues(alpha: 0.10));

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _Tile(
            label: l.panelGpsLabel,
            value: _SignalBars(level: level, color: sigColor),
            sub: accTxt.isEmpty ? sigLabel : '$sigLabel · $accTxt',
            valueColor: sigColor,
          ),
          divider(),
          _Tile(
            label: l.panelSatsLabel,
            value: satsValue,
            sub: satsSub,
            valueColor: satsColor,
          ),
          divider(),
          _Tile(
            label: l.panelSpeedLabel,
            value: speedValue,
            sub: showSpeed
                ? (moving ? l.trainMoving : l.trainStopped)
                : '',
            valueColor: speedColor,
          ),
          divider(),
          _Tile(
            label: l.panelNetLabel,
            value: netValue,
            sub: _net == null ? '' : (hasInternet && connected ? l.netOnline : ''),
            valueColor: netColor,
          ),
        ],
      ),
    );
  }
}
