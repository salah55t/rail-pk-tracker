// ignore_for_file: deprecated_member_use

/// Neon corridor painter — the whole visual surface of the app:
/// a black canvas, the Réghaïa → Tadjenant corridor drawn as a glowing
/// neon-green rail line, station ticks with names along the line, and a
/// red train dot (plus a faint raw-GPS halo). No tiles, no network.
///
/// Zoom-aware rendering: [CorridorPainter.viewScale] is the current
/// InteractiveViewer zoom. Geometry is drawn in world units (the rail line
/// thickens as you zoom in), while text, dots and ticks are drawn at
/// 1/viewScale so they keep a CONSTANT size on screen. Station labels are
/// placed greedily with collision culling: as you zoom in, points spread
/// apart and more labels fit — crowded labels can never overlap.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/corridor.dart';

/// One train position to render. Two rendering modes:
///  - trusted (snapped/estimated/stopped): red neon dot ON the rail at the
///    snapped chainage + faint blue halo at the raw fix.
///  - not trusted (off-track / low accuracy / no snap): a BLUE "you are
///    here" marker at the RAW GPS position — even outside the rail — with
///    a dashed connector toward the nearest rail point when [hasAnchor].
class TrainDot {
  final double pkM;
  final double? rawLat;
  final double? rawLon;
  final double? accuracyM;
  final String label; // PK formatted, shown next to the dot
  /// True when pkM is a trusted snapped chainage (draw the red train dot).
  final bool trusted;
  /// True when pkM is a meaningful anchor (e.g. nearest chainage while
  /// off-track) so the dashed connector may be drawn toward the rail.
  final bool hasAnchor;
  const TrainDot({
    required this.pkM,
    this.rawLat,
    this.rawLon,
    this.accuracyM,
    this.label = '',
    this.trusted = true,
    this.hasAnchor = true,
  });
}

/// Projects the corridor onto the canvas: equirectangular meters, fit to the
/// available rect with padding. Deterministic and fully offline. Also maps
/// any PK or lat/lon back into canvas space with the same fit.
///
/// Strip orientation: when [rotateToFit] is true and rotating the corridor
/// by 90° yields a larger fit scale (portrait phone vs a wide line), the
/// projection rotates so the line runs down the screen — start at the top,
/// end at the bottom, PK increasing downward.
class CorridorProjection {
  final List<Offset> line;
  final List<Offset> stations;
  final double scale;
  final Size size;
  final bool rotated;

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
    this.rotated,
  );

  Offset _rotate(Offset p) => Offset(-p.dy, p.dx);

  Offset _rawProj(double lat, double lon) {
    final raw = Offset(
        (lon - _originLonLat.dx) * _kx, -(lat - _originLonLat.dy) * _ky);
    return rotated ? _rotate(raw) : raw;
  }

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
    List<TrainDot> trains, {
    bool rotateToFit = true,
  }) {
    if (corridor.coords.length < 2) {
      return CorridorProjection._(const [], const [], 1, size, 1, 1,
          Offset(corridor.coords.isEmpty ? 0 : corridor.coords.first[1],
              corridor.coords.isEmpty ? 0 : corridor.coords.first[0]),
          Rect.zero,
          false);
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

    Offset rotate(Offset p) => Offset(-p.dy, p.dx);

    final rawLine =
        corridor.coords.map((c) => rawProj(c[0], c[1])).toList();
    final rawStations =
        corridor.stations.map((s) => rawProj(s.lat, s.lon)).toList();

    // Every point that defines the fit (line + stations), in the SAME
    // coordinate space as the line.
    Rect bboxOf(List<Offset> pts) {
      var b = Rect.fromPoints(pts.first, pts.first);
      for (final p in pts) {
        b = b.expandToInclude(Rect.fromPoints(p, p));
      }
      return b;
    }

    final w = math.max(1.0, size.width - 2 * padding);
    final h = math.max(1.0, size.height - 2 * padding);

    double fitScale(Rect b) =>
        (b.width > 0 && b.height > 0)
            ? math.min(w / b.width, h / b.height)
            : 1.0;

    // NOTE: only the corridor itself (line + stations) defines the fit.
    // Raw GPS fixes are NOT part of the bbox: a fix far outside the rail
    // (user testing at home) must never shrink the whole corridor view.
    final plainPts = <Offset>[...rawStations, ...rawLine];
    final bbox = bboxOf(plainPts);
    final plainScale = fitScale(bbox);

    // Strip orientation: rotate 90° only when that yields a bigger fit
    // (portrait viewport with a wide line). East→down: start at the top,
    // PK increasing downward.
    final rotLine = rawLine.map(rotate).toList();
    final rotPts = <Offset>[
      ...rawStations.map(rotate),
      ...rotLine,
    ];
    final rotBbox = bboxOf(rotPts);
    final rotScale = fitScale(rotBbox);
    final useRotated = rotateToFit && rotScale > plainScale;

    final chosenLine = useRotated ? rotLine : rawLine;
    final chosenStations =
        useRotated ? rawStations.map(rotate).toList() : rawStations;
    final chosenBbox = useRotated ? rotBbox : bbox;
    final sClampedRaw = useRotated ? rotScale : plainScale;
    final sClamped =
        sClampedRaw.isFinite && sClampedRaw > 0 ? sClampedRaw : 1.0;

    final cx = (size.width - chosenBbox.width * sClamped) / 2 -
        chosenBbox.left * sClamped;
    final cy = (size.height - chosenBbox.height * sClamped) / 2 -
        chosenBbox.top * sClamped;
    Offset toCanvas(Offset p) =>
        Offset(p.dx * sClamped + cx, p.dy * sClamped + cy);

    return CorridorProjection._(
      chosenLine.map(toCanvas).toList(growable: false),
      chosenStations.map(toCanvas).toList(growable: false),
      sClamped,
      size,
      kx,
      ky,
      origin,
      chosenBbox,
      useRotated,
    );
  }
}

/// Paints: black background → neon glow rail line → PK ticks → station
/// ticks + names (collision-culled) → raw GPS halo → red train dot with
/// glow → PK label. All UI chrome is sized in screen pixels via [viewScale].
class CorridorPainter extends CustomPainter {
  final CorridorData corridor;
  final List<TrainDot> trains;
  final String Function(Station) stationLabel;

  /// Current InteractiveViewer zoom (1.0 = full-line fit view). Text, dots
  /// and ticks are drawn at 1/viewScale so they keep a constant on-screen
  /// size while the geometry spreads apart when zooming.
  final double viewScale;

  /// Allow the 90° strip rotation when it yields a bigger fit.
  final bool rotateToFit;

  /// Precomputed projection shared with the host widget (locate buttons).
  /// When null the painter builds it itself from [corridor] and [size].
  final CorridorProjection? proj;

  final double labelFontSize;
  final bool showStationNames;
  final bool showPkTicks;

  CorridorPainter({
    required this.corridor,
    required this.trains,
    required this.stationLabel,
    this.viewScale = 1.0,
    this.rotateToFit = true,
    this.proj,
    this.labelFontSize = 10,
    this.showStationNames = true,
    this.showPkTicks = true,
  });

  static const Color neonGreen = Color(0xFF39FF14);
  static const Color neonRed = Color(0xFFFF1744);
  static const Color youBlue = Color(0xFF2196F3);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.black);
    if (corridor.coords.length < 2) return;

    final p = proj ??
        CorridorProjection.build(corridor, size, 46, trains,
            rotateToFit: rotateToFit);
    if (p.line.length < 2) return;

    _paintRail(canvas, p);
    if (showPkTicks) _paintPkTicks(canvas, p, corridor);
    if (showStationNames) _paintStations(canvas, p);
    _paintTrains(canvas, p, corridor);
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
    final vs = viewScale.clamp(1.0, 32.0).toDouble();
    // Pick a tick step so ticks stay readable on screen: at least ~110 px
    // apart after zoom (world scale × zoom).
    final pxPerKm = proj.scale * 1000 * vs;
    const steps = [50, 25, 10, 5];
    var step = 50;
    for (final s in steps) {
      if (s * pxPerKm >= 110) {
        step = s;
        break;
      }
    }
    final tickLen = 7.0 / vs;
    for (var km = 0; km * 1000 <= c.lengthM; km += step) {
      final p = proj.posOfPk(c, km * 1000.0);
      if (p == null) continue;
      canvas.drawLine(
          p,
          p.translate(0, -tickLen),
          Paint()
            ..color = neonGreen.withValues(alpha: 0.55)
            ..strokeWidth = 1.4 / vs);
      final tp = TextPainter(
        text: TextSpan(
            text: '$km',
            style: TextStyle(
                fontSize: 8 / vs,
                color: Colors.green.shade200.withValues(alpha: 0.8),
                fontFamily: 'monospace')),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, p.translate(-tp.width / 2, -tickLen - 3.0 / vs - tp.height));
    }
  }

  void _paintStations(Canvas canvas, CorridorProjection proj) {
    final vs = viewScale.clamp(1.0, 32.0).toDouble();
    final n = math.min(corridor.stations.length, proj.stations.length);
    // Greedy collision culling: place labels in PK order, trying a few
    // offsets per station; skip the text (keep the dot) when nothing fits.
    // Zooming spreads the geometry apart while labels stay constant-size,
    // so more labels appear naturally as you zoom in.
    final placed = <Rect>[];
    final dotR = 3.0 / vs;
    final ringR = 6.2 / vs;
    final d1 = 15.0 / vs;
    final d2 = 31.0 / vs;

    for (var i = 0; i < n; i++) {
      final s = corridor.stations[i];
      final p = proj.stations[i];

      canvas.drawCircle(
          p, dotR, Paint()..color = Colors.white.withValues(alpha: 0.9));
      canvas.drawCircle(
          p,
          ringR,
          Paint()
            ..color = neonGreen.withValues(alpha: 0.4)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2 / vs);

      final tp = TextPainter(
        text: TextSpan(
            text: stationLabel(s),
            style: TextStyle(
                fontSize: labelFontSize / vs,
                color: Colors.white.withValues(alpha: 0.92))),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 140 / vs);

      final dx = (p.dx - tp.width / 2)
          .clamp(2.0, math.max(2.0, proj.size.width - tp.width - 2))
          .toDouble();

      // Candidate offsets: primary side alternates by index so labels
      // balance along the line; each side gets a near and a far distance.
      final candidates = i.isEven
          ? [d1, -d1, d2, -d2]
          : [-d1, d1, -d2, d2];

      Rect? chosen;
      double? chosenTop;
      double? leaderEndDy;
      for (final d in candidates) {
        final above = d > 0;
        final dist = d.abs();
        final top = above ? p.dy - dist - tp.height : p.dy + dist - tp.height / 2;
        final rect = Rect.fromLTWH(dx - 2, top - 2, tp.width + 4, tp.height + 4);
        // Keep the label on the canvas and clear of every placed label.
        if (rect.top < 1 || rect.bottom > proj.size.height - 1) continue;
        var collides = false;
        for (final q in placed) {
          if (q.overlaps(rect)) {
            collides = true;
            break;
          }
        }
        if (collides) continue;
        chosen = rect;
        chosenTop = top;
        leaderEndDy = above ? p.dy - dist + 2 / vs : p.dy + dist - 2 / vs;
        break;
      }

      if (chosen == null || chosenTop == null || leaderEndDy == null) {
        continue; // too crowded at this zoom — dot only
      }
      placed.add(chosen);
      canvas.drawLine(
        p,
        Offset(p.dx, leaderEndDy),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.35)
          ..strokeWidth = 0.8 / vs,
      );
      tp.paint(canvas, Offset(dx, chosenTop));
    }
  }

  void _paintTrains(
      Canvas canvas, CorridorProjection proj, CorridorData c) {
    final vs = viewScale.clamp(1.0, 32.0).toDouble();
    for (final t in trains) {
      final rawP = (t.rawLat != null && t.rawLon != null)
          ? proj.posOfLatLng(t.rawLat!, t.rawLon!)
          : null;

      if (!t.trusted) {
        // OFF-TRACK / LOW-ACCURACY: show the REAL position as a blue "you
        // are here" marker, even when it is kilometres outside the rail.
        // No red dot on the line (that was the fake PK flash).
        if (rawP == null) continue;
        final acc = (t.accuracyM ?? 0).clamp(0, 400).toDouble();
        final r = (acc * proj.scale).clamp(6.0, 60.0).toDouble();
        canvas.drawCircle(rawP, r,
            Paint()..color = youBlue.withValues(alpha: 0.12));
        canvas.drawCircle(
            rawP,
            r,
            Paint()
              ..color = youBlue.withValues(alpha: 0.8)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4 / vs);
        // Dashed connector toward the nearest rail point (when anchored).
        if (t.hasAnchor) {
          final anchor = proj.posOfPk(c, t.pkM);
          if (anchor != null) {
            _drawDashedLine(
              canvas,
              rawP,
              anchor,
              Paint()
                ..color = youBlue.withValues(alpha: 0.75)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.2 / vs,
              dash: 7 / vs,
              gap: 6 / vs,
            );
          }
        }
        // The marker itself: blue dot + white ring, constant screen size.
        canvas.drawCircle(rawP, 6.5 / vs, Paint()..color = youBlue);
        canvas.drawCircle(
            rawP,
            6.5 / vs,
            Paint()
              ..color = Colors.white
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.8 / vs);
        continue;
      }

      final snapped = proj.posOfPk(c, t.pkM);
      if (snapped == null) continue;

      if (rawP != null) {
        final acc = (t.accuracyM ?? 0).clamp(0, 400).toDouble();
        // px-per-meter is proj.scale (projection space is meters); the halo
        // radius is geographic (real accuracy circle), the stroke stays
        // constant on screen.
        final r = (acc * proj.scale).clamp(4.0, 40.0).toDouble();
        canvas.drawCircle(
            rawP,
            r,
            Paint()
              ..color = youBlue.withValues(alpha: 0.25)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4 / vs);
      }

      canvas.drawCircle(
          snapped,
          16 / vs,
          Paint()
            ..color = neonRed.withValues(alpha: 0.35)
            ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 10 / vs));
      canvas.drawCircle(snapped, 7 / vs, Paint()..color = neonRed);
      canvas.drawCircle(
          snapped,
          7 / vs,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6 / vs);

      if (t.label.isNotEmpty) {
        final tp = TextPainter(
          text: TextSpan(
              text: t.label,
              style: TextStyle(
                  fontSize: 12 / vs,
                  color: neonRed,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.bold)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, snapped.translate(-tp.width / 2, -tp.height - 18 / vs));
      }
    }
  }

  /// Straight dashed segment (for the you-marker → rail connector).
  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint,
      {double dash = 7, double gap = 6}) {
    final path = Path()
      ..moveTo(a.dx, a.dy)
      ..lineTo(b.dx, b.dy);
    for (final m in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < m.length) {
        final end = math.min(dist + dash, m.length);
        canvas.drawPath(m.extractPath(dist, end), paint);
        dist = end + gap;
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
          old.trains[i].label != trains[i].label ||
          old.trains[i].trusted != trains[i].trusted ||
          old.trains[i].hasAnchor != trains[i].hasAnchor) {
        return true;
      }
    }
    return old.corridor != corridor ||
        old.viewScale != viewScale ||
        old.rotateToFit != rotateToFit ||
        old.proj != proj ||
        old.labelFontSize != labelFontSize ||
        old.showStationNames != showStationNames ||
        old.showPkTicks != showPkTicks;
  }
}
