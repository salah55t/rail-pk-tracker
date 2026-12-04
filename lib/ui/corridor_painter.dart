// ignore_for_file: deprecated_member_use

/// Neon corridor painter — the whole visual surface of the app:
/// a black canvas, the Réghaïa → Tadjenant corridor drawn as a glowing
/// neon-green rail line, station ticks with names along the line, and a
/// red train dot (plus a faint raw-GPS halo). No tiles, no network.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/corridor.dart';

/// One train position to render (chainage along the corridor + raw fix).
class TrainDot {
  final double pkM;
  final double? rawLat;
  final double? rawLon;
  final double? accuracyM;
  final String label; // PK formatted, shown next to the dot
  const TrainDot({
    required this.pkM,
    this.rawLat,
    this.rawLon,
    this.accuracyM,
    this.label = '',
  });
}

/// Projects the corridor onto the canvas: equirectangular meters, fit to the
/// available rect with padding. Deterministic and fully offline. Also maps
/// any PK or lat/lon back into canvas space with the same fit.
class CorridorProjection {
  final List<Offset> line;
  final List<Offset> stations;
  final double scale;
  final Size size;

  final double _kx;
  final double _ky;
  final Offset _originLonLat; // lon0, lat0 of the projection origin
  final Rect _bbox;

  static const double _mPerDegLat = 111320.0;

  CorridorProjection._(
    this.line,
    this.stations,
    this.scale,
    this.size,
    this._kx,
    this._ky,
    this._originLonLat,
    this._bbox,
  );

  Offset _rawProj(double lat, double lon) => Offset(
      (lon - _originLonLat.dx) * _kx, -(lat - _originLonLat.dy) * _ky);

  Offset posOfLatLng(double lat, double lon) {
    final raw = _rawProj(lat, lon);
    final cx = (size.width - _bbox.width * scale) / 2 - _bbox.left * scale;
    final cy = (size.height - _bbox.height * scale) / 2 - _bbox.top * scale;
    return Offset(raw.dx * scale + cx, raw.dy * scale + cy);
  }

  /// Canvas position of a chainage, interpolating on the pre-projected line.
  Offset? posOfPk(CorridorData corridor, double pkM) {
    final cum = corridor.cumDistM;
    if (cum.length < 2 || line.length != cum.length) return null;
    final pk = pkM.clamp(0.0, corridor.lengthM).toDouble();
    var lo = 0, hi = cum.length - 1;
    while (lo < hi - 1) {
      final mid = (lo + hi) ~/ 2;
      if (cum[mid] <= pk) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final segLen = cum[hi] - cum[lo];
    var t = 0.0;
    if (segLen > 0) {
      t = ((pk - cum[lo]) / segLen).clamp(0.0, 1.0).toDouble();
    }
    return Offset.lerp(line[lo], line[hi], t);
  }

  static CorridorProjection build(
    CorridorData corridor,
    Size size,
    double padding,
    List<TrainDot> trains,
  ) {
    if (corridor.coords.length < 2) {
      return CorridorProjection._(const [], const [], 1, size, 1, 1,
          Offset(corridor.coords.isEmpty ? 0 : corridor.coords.first[1],
              corridor.coords.isEmpty ? 0 : corridor.coords.first[0]),
          Rect.zero);
    }
    var meanLat = 0.0;
    for (final c in corridor.coords) {
      meanLat += c[0];
    }
    meanLat /= corridor.coords.length;
    final kx = _mPerDegLat * math.cos(meanLat * math.pi / 180.0);
    final ky = _mPerDegLat;
    final origin = Offset(corridor.coords.first[1], corridor.coords.first[0]);

    Offset rawProj(double lat, double lon) =>
        Offset((lon - origin.dx) * kx, -(lat - origin.dy) * ky);

    Rect expandPt(Rect r, Offset p) => r.expandToInclude(Rect.fromPoints(p, p));

    final rawLine =
        corridor.coords.map((c) => rawProj(c[0], c[1])).toList();
    final rawStations =
        corridor.stations.map((s) => rawProj(s.lat, s.lon)).toList();

    Rect bbox = Rect.fromPoints(rawLine.first, rawLine.first);
    for (final p in rawLine) {
      bbox = expandPt(bbox, p);
    }
    for (final p in rawStations) {
      bbox = expandPt(bbox, p);
    }
    for (final t in trains) {
      if (t.rawLat != null && t.rawLon != null) {
        bbox = expandPt(bbox, rawProj(t.rawLat!, t.rawLon!));
      }
    }

    final w = size.width - 2 * padding;
    final h = size.height - 2 * padding;
    final s = (bbox.width > 0 && bbox.height > 0)
        ? math.min(w / bbox.width, h / bbox.height)
        : 1.0;
    final sClamped = s.isFinite && s > 0 ? s : 1.0;

    Offset toCanvas(Offset p) {
      final cx = (size.width - bbox.width * sClamped) / 2 - bbox.left * sClamped;
      final cy = (size.height - bbox.height * sClamped) / 2 - bbox.top * sClamped;
      return Offset(p.dx * sClamped + cx, p.dy * sClamped + cy);
    }

    return CorridorProjection._(
      rawLine.map(toCanvas).toList(growable: false),
      rawStations.map(toCanvas).toList(growable: false),
      sClamped,
      size,
      kx,
      ky,
      origin,
      bbox,
    );
  }
}

/// Paints: black background → neon glow rail line → PK ticks → station
/// ticks + names → raw GPS halo → red train dot with glow → PK label.
class CorridorPainter extends CustomPainter {
  final CorridorData corridor;
  final List<TrainDot> trains;
  final String Function(Station) stationLabel;
  final double labelFontSize;
  final bool showStationNames;
  final bool showPkTicks;

  CorridorPainter({
    required this.corridor,
    required this.trains,
    required this.stationLabel,
    this.labelFontSize = 9,
    this.showStationNames = true,
    this.showPkTicks = true,
  });

  static const Color neonGreen = Color(0xFF39FF14);
  static const Color neonRed = Color(0xFFFF1744);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.black);
    if (corridor.coords.length < 2) return;

    final proj = CorridorProjection.build(corridor, size, 46, trains);
    if (proj.line.length < 2) return;

    _paintRail(canvas, proj);
    if (showPkTicks) _paintPkTicks(canvas, proj, corridor);
    if (showStationNames) _paintStations(canvas, proj);
    _paintTrains(canvas, proj, corridor);
  }

  void _paintRail(Canvas canvas, CorridorProjection proj) {
    final path = Path()..addPolygon(proj.line, false);

    canvas.drawPath(
      path,
      Paint()
        ..color = neonGreen.withValues(alpha: 0.20)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 14
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 14),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = neonGreen.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 5),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = neonGreen
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  void _paintPkTicks(Canvas canvas, CorridorProjection proj, CorridorData c) {
    for (var km = 0; km <= c.lengthM / 1000; km += 50) {
      final p = proj.posOfPk(c, km * 1000.0);
      if (p == null) continue;
      canvas.drawLine(
          p,
          p.translate(0, -7),
          Paint()
            ..color = neonGreen.withValues(alpha: 0.55)
            ..strokeWidth = 1.4);
      final tp = TextPainter(
        text: TextSpan(
            text: '$km',
            style: TextStyle(
                fontSize: 8,
                color: Colors.green.shade200.withValues(alpha: 0.8),
                fontFamily: 'monospace')),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, p.translate(-tp.width / 2, -10 - tp.height));
    }
  }

  void _paintStations(Canvas canvas, CorridorProjection proj) {
    final n = math.min(corridor.stations.length, proj.stations.length);
    for (var i = 0; i < n; i++) {
      final s = corridor.stations[i];
      final p = proj.stations[i];

      canvas.drawCircle(
          p, 3.0, Paint()..color = Colors.white.withValues(alpha: 0.9));
      canvas.drawCircle(
          p,
          6.2,
          Paint()
            ..color = neonGreen.withValues(alpha: 0.4)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2);

      // label: alternate above/below in 4 tiers to reduce collisions
      final tier = i % 4;
      final above = tier == 0 || tier == 2;
      final dy = (tier == 0 || tier == 1) ? 16.0 : 33.0;

      final tp = TextPainter(
        text: TextSpan(
            text: stationLabel(s),
            style: TextStyle(
                fontSize: labelFontSize,
                color: Colors.white.withValues(alpha: 0.92))),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 120);

      final dx =
          (p.dx - tp.width / 2).clamp(2.0, math.max(2.0, proj.size.width - tp.width - 2)).toDouble();
      final ty = above ? p.dy - dy - tp.height : p.dy + dy - tp.height / 2;
      canvas.drawLine(
        p,
        Offset(p.dx, above ? p.dy - dy + 2 : p.dy + dy - 2),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.35)
          ..strokeWidth = 0.8,
      );
      tp.paint(canvas, Offset(dx, ty));
    }
  }

  void _paintTrains(
      Canvas canvas, CorridorProjection proj, CorridorData c) {
    for (final t in trains) {
      final snapped = proj.posOfPk(c, t.pkM);
      if (snapped == null) continue;

      if (t.rawLat != null && t.rawLon != null) {
        final rawP = proj.posOfLatLng(t.rawLat!, t.rawLon!);
        final acc = (t.accuracyM ?? 0).clamp(0, 400).toDouble();
        // px-per-meter is proj.scale (projection space is meters)
        final r = (acc * proj.scale).clamp(4.0, 40.0).toDouble();
        canvas.drawCircle(
            rawP,
            r,
            Paint()
              ..color = const Color(0xFF2196F3).withValues(alpha: 0.25)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4);
      }

      canvas.drawCircle(
          snapped,
          16,
          Paint()
            ..color = neonRed.withValues(alpha: 0.35)
            ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 10));
      canvas.drawCircle(snapped, 7, Paint()..color = neonRed);
      canvas.drawCircle(
          snapped,
          7,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6);

      if (t.label.isNotEmpty) {
        final tp = TextPainter(
          text: TextSpan(
              text: t.label,
              style: const TextStyle(
                  fontSize: 12,
                  color: neonRed,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.bold)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, snapped.translate(-tp.width / 2, -tp.height - 18));
      }
    }
  }

  @override
  bool shouldRepaint(covariant CorridorPainter old) {
    if (old.trains.length != trains.length) return true;
    for (var i = 0; i < trains.length; i++) {
      if (old.trains[i].pkM != trains[i].pkM ||
          old.trains[i].rawLat != trains[i].rawLat ||
          old.trains[i].rawLon != trains[i].rawLon ||
          old.trains[i].label != trains[i].label) {
        return true;
      }
    }
    return old.corridor != corridor ||
        old.labelFontSize != labelFontSize ||
        old.showStationNames != showStationNames ||
        old.showPkTicks != showPkTicks;
  }
}
