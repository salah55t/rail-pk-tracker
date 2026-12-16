// v1.4.3: compact one-line live status strip on the main screen — the same
// four readouts as v1.4.2 (GPS signal · satellites · speed · network) but
// squeezed into a single ~25 px row so the map stays visible:
//
//   [▁▃▅▇ ±8m] | [🛰 8/12] | [45 km/h] | [📶 واي فاي]
//
// Each cell is an icon/graphic + a short inline value; the long labels that
// used to sit above/below each tile are now tooltips (long-press a cell).
// Data sources unchanged: the snap state stream (speed + accuracy), the
// tracking-service method channel (satellite counters + average C/N0) and
// the OS connectivity stack (network type + reachability), polled every
// 4 s. Everything is guarded: a failed poll only leaves the cell on "–",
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

/// One compact status cell: graphic + short value on a single line, all
/// FittedBox-scaled so a long Arabic label can never overflow. A [tip]
/// (optional) restores the detail the v1.4.2 subtitle used to show.
class _Cell extends StatelessWidget {
  const _Cell({required this.value, this.tip = ''});

  final Widget value;
  final String tip;

  @override
  Widget build(BuildContext context) {
    final child = FittedBox(fit: BoxFit.scaleDown, child: value);
    return Expanded(
      child: Center(
        child: tip.isEmpty
            ? child
            : Tooltip(
                message: tip,
                preferBelow: false,
                triggerMode: TooltipTriggerMode.longPress,
                child: child,
              ),
      ),
    );
  }
}

/// The compact 4-bar GPS signal meter (ascending bars, like the classic
/// phone signal icon). [level] 0..4 — bars below the level are dim.
class _SignalBars extends StatelessWidget {
  const _SignalBars({required this.level, required this.color});

  final int level;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 12,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < 4; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            Container(
              width: 4,
              height: 3.0 + i * 3.0,
              decoration: BoxDecoration(
                color: i < level
                    ? color
                    : Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(1),
                boxShadow: i < level && level >= 3
                    ? [BoxShadow(color: color.withValues(alpha: 0.55), blurRadius: 4)]
                    : null,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Small piece of text used inside cells (13 px bold mono numbers, 10-11 px
/// labels). Kept local so the strip reads as one visual line.
TextStyle _numStyle(Color c) => TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.bold,
    fontFamily: 'monospace',
    color: c);

TextStyle _lblStyle(Color c) =>
    TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c);

/// The full compact 4-cell strip (single line, ~25 px tall).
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
    // never throw; a failure just keeps the last known cell state.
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

    // --- cell 1: GPS signal ------------------------------------------------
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
    // Inline text next to the bars: accuracy when we have it, otherwise the
    // quality/state label (acquiring, lost, stale...). The full quality text
    // stays available in the tooltip — the HUD chip below repeats it anyway.
    final hasAcc = widget.hasFix && !widget.lost;
    final inlineTxt =
        hasAcc ? '±${widget.accM.toStringAsFixed(0)}m' : sigLabel;
    final sigTip = hasAcc ? '$sigLabel · ±${widget.accM.toStringAsFixed(0)}m' : sigLabel;
    final sigCell = _Cell(
      tip: '${l.panelGpsLabel}: $sigTip',
      value: Row(mainAxisSize: MainAxisSize.min, children: [
        _SignalBars(level: level, color: sigColor),
        const SizedBox(width: 5),
        Text(inlineTxt, maxLines: 1, softWrap: false, style: _lblStyle(sigColor)),
      ]),
    );

    // --- cell 2: satellites --------------------------------------------------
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
    Widget satsValue;
    String satsTip = '${l.panelSatsLabel}: ${l.satsStandby}';
    if (used == null) {
      satsValue = Text('–', style: _numStyle(Colors.grey.shade600));
    } else {
      final c = used >= 8
          ? CorridorPainter.neonGreen
          : used >= 4
              ? const Color(0xFFFFAB00)
              : const Color(0xFFFF5252);
      satsTip =
          '${l.panelSatsLabel}: $used ${l.satsUsedInView}'
          '${view != null ? ' / $view' : ''}';
      satsValue = Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.satellite_alt_outlined, size: 13, color: c),
        const SizedBox(width: 3),
        Text.rich(
          TextSpan(children: [
            TextSpan(text: '$used', style: _numStyle(c)),
            TextSpan(
              text: '/' + (view?.toString() ?? '?'),
              style: TextStyle(
                  fontSize: 10,
                  fontFamily: 'monospace',
                  color: Colors.grey.shade500),
            ),
          ]),
        ),
      ]);
    }
    final satsCell = _Cell(tip: satsTip, value: satsValue);

    // --- cell 3: speed -------------------------------------------------------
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
                  text: speedKmh.toStringAsFixed(0), style: _numStyle(speedColor)),
              TextSpan(
                text: ' km/h',
                style: TextStyle(
                    fontSize: 9, color: Colors.grey.shade500),
              ),
            ]),
          )
        : Text('–', style: _numStyle(Colors.grey.shade600));
    final speedCell = _Cell(
      tip: showSpeed
          ? '${l.panelSpeedLabel}: ${moving ? l.trainMoving : l.trainStopped}'
          : l.panelSpeedLabel,
      value: speedValue,
    );

    // --- cell 4: network -----------------------------------------------------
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
    final netValue = Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(netIcon, size: 13, color: netColor),
      const SizedBox(width: 3),
      Text(netLabel, maxLines: 1, softWrap: false, style: _lblStyle(netColor)),
    ]);
    final netCell = _Cell(
      tip: '${l.panelNetLabel}: $netLabel',
      value: netValue,
    );

    Widget divider() => Container(
        width: 1,
        height: 14,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        color: Colors.white.withValues(alpha: 0.10));

    // One line, ~25 px: vertical padding 4 + tallest cell (~17 px).
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          sigCell,
          divider(),
          satsCell,
          divider(),
          speedCell,
          divider(),
          netCell,
        ],
      ),
    );
  }
}
