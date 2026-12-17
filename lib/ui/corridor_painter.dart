// ignore_for_file: deprecated_member_use

/// Neon corridor painter — the whole visual surface of the app:
/// a black canvas, the Réghaïa → Tadjenant corridor drawn as a glowing
/// neon-green rail line, station ticks with names along the line, and a
/// compass-rotated location marker at the RAW GPS position. No tiles, no
/// network.
///
/// Zoom-aware rendering: [CorridorPainter.viewScale] is the current
/// InteractiveViewer zoom. Geometry is drawn in world units (the rail band
/// thickens as you zoom in, with an extra super-linear boost so the line
/// reads boldly at high zoom), while text, dots and ticks are drawn at
/// 1/viewScale so they keep a CONSTANT size on screen. Station labels are
/// bigger + weightier with a dark halo (map-label practice) and are placed
/// greedily with collision culling: as you zoom in, points spread apart and
/// more labels fit — crowded labels can never overlap. Dark direction
/// chevrons along the line and a heading arrow on the moving train dot show
/// the direction of travel (increasing PK = Réghaïa → Tadjenanet eastbound).
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../models/corridor.dart';
import '../services/track_recorder_service.dart' show MapTrack;
import '../services/waypoint_service.dart';

/// One train position to render. The MAIN location marker is always drawn
/// at the RAW GPS position — the user's exact location, NOT necessarily on
/// the rail (navigation-app practice) — and ROTATES with the movement
/// heading (compass-arrow, Google-Maps blue-arrow style). Extras:
///  - trusted (snapped/estimated/stopped): a small anchor dot marks the
///    snapped chainage ON the rail; a faint dashed connector ties the raw
///    marker to it (the PK value comes from that anchor).
///  - not trusted (off-track / low accuracy / no snap): a dashed connector
///    toward the nearest rail point when [hasAnchor].
///
/// Signal-aware rendering (user request: colors per GPS quality, pale when
/// stale, never disappearing):
///  - [color]: GPS signal-quality color (see [CorridorPainter.signalColor]);
///    null keeps the legacy scheme (red trusted / blue untrusted).
///  - [opacity]: 1.0 on a fresh fix, fading toward ~0.3 as the fix ages
///    (the "pale when no update came" look).
///  - [fresh]: fix younger than the staleness window → the host draws the
///    live pulse ripple around this dot.
///  - [stale]: no update recently → dashed staleness ring around the dot.
class TrainDot {
  final double pkM;
  final double? rawLat;
  final double? rawLon;
  final double? accuracyM;
  final String label; // PK formatted, shown next to the dot
  /// True when pkM is a trusted snapped chainage (draw the train dot).
  final bool trusted;
  /// True when pkM is a meaningful anchor (e.g. nearest chainage while
  /// off-track) so the dashed connector may be drawn toward the rail.
  final bool hasAnchor;
  final Color? color;
  final double opacity;
  final bool fresh;
  final bool stale;
  /// Smoothed discrete travel direction from the snap engine
  /// ('eastbound' | 'westbound' | 'stopped'). Used to rotate the marker
  /// along the track tangent when no raw heading is available (watch mode).
  final String direction;
  /// Compass-smooth movement heading in degrees clockwise from north
  /// (course over ground). When present, the location marker ROTATES to
  /// point where the train is actually heading (Google-Maps blue arrow).
  /// null → fall back to [direction] / plain dot.
  final double? headingDeg;
  const TrainDot({
    required this.pkM,
    this.rawLat,
    this.rawLon,
    this.accuracyM,
    this.label = '',
    this.trusted = true,
    this.hasAnchor = true,
    this.color,
    this.opacity = 1.0,
    this.fresh = false,
    this.stale = false,
    this.direction = 'stopped',
    this.headingDeg,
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

  /// Inverse of [posOfLatLng] (v1.3.8 "pro map"): canvas position ->
  /// (lat, lon). Powers the LONG-PRESS reference-point drop: any point on
  /// the canvas — on the rail, beside it or far away — maps back to its
  /// real geographic coordinates. Returns null on a degenerate projection.
  (double, double)? latLngOfPos(Offset p) {
    if (scale <= 0 || size.width <= 0 || size.height <= 0) return null;
    final cx = (size.width - _bbox.width * scale) / 2 - _bbox.left * scale;
    final cy = (size.height - _bbox.height * scale) / 2 - _bbox.top * scale;
    var raw = Offset((p.dx - cx) / scale, (p.dy - cy) / scale);
    // Undo the optional 90° strip rotation (its own inverse transpose).
    if (rotated) raw = Offset(raw.dy, -raw.dx);
    final lon = _originLonLat.dx + raw.dx / _kx;
    final lat = _originLonLat.dy - raw.dy / _ky;
    return (lat, lon);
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

  /// Canvas position + unit tangent pointing toward INCREASING PK, at a
  /// chainage. Used by the direction chevrons along the rail and the
  /// heading arrow on the moving train dot.
  (Offset, Offset)? posTangentOfPk(CorridorData corridor, double pkM) {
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
    final Offset pos = Offset.lerp(line[lo], line[hi], t) ?? line[lo];
    // Unit tangent of the local segment; when the segment is degenerate
    // (duplicated points) look at the nearest usable neighbour segment.
    Offset? u;
    for (var k = hi; k < line.length - 1 && u == null; k++) {
      final d = line[k + 1] - line[k];
      if (d.distance > 1e-6) u = d / d.distance;
    }
    for (var k = lo; k > 0 && u == null; k--) {
      final d = line[k] - line[k - 1];
      if (d.distance > 1e-6) u = d / d.distance;
    }
    if (u == null) return null;
    return (pos, u);
  }

  /// Maps a geographic heading (degrees, clockwise from north) to the canvas
  /// angle (radians) of that direction under this projection: the east unit
  /// maps to (kx, 0), the north unit to (0, -ky), then the optional 90°
  /// strip rotation is applied. Uniform fit-scale does not change angles.
  double headingToCanvasAngle(double headingDeg) {
    final r = headingDeg * math.pi / 180.0;
    var v = Offset(_kx * math.sin(r), -_ky * math.cos(r));
    if (rotated) v = _rotate(v);
    return math.atan2(v.dy, v.dx);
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

/// Paints: black background → two thin dashed neon rail lines → PK ticks →
/// station ticks + names (collision-culled) → recorded tracks → raw GPS halo →
/// red train dot with glow → PK label. All UI chrome is sized in screen
/// pixels via [viewScale].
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

  /// v1.3.8 "pro map": user reference points (long-press pins). Drawn at
  /// their raw lat/lon so a point stays pinned to its real-world position
  /// even far outside the rail.
  final List<RefPoint> waypoints;

  /// v1.3.8: current map rotation (radians, clockwise on screen). Text
  /// labels and pins are COUNTER-ROTATED around their anchors so they stay
  /// screen-horizontal while the map rotates — the Google-Maps / flutter_map
  /// label practice (labels must never rotate with the map).
  final double bearingRad;

  /// v1.4.5: recorded GPS tracks drawn as thin polylines over the map
  /// (inside or outside the rail corridor).
  final List<MapTrack> tracks;

  /// v1.4.5: the part of the world (canvas) currently visible through the
  /// camera, used to CULL the dashed rail + chevrons at deep zoom — without
  /// this the painter would dash 334 km of rail on every pan frame. Null
  /// means "draw everything" (legacy callers / tests).
  final Rect? visibleWorldRect;

  /// Deepest zoom the map allows. Shared with the gesture engine so the
  /// painter's screen-size maths and the camera clamp can never disagree.
  static const double maxViewScale = 320.0;

  CorridorPainter({
    required this.corridor,
    required this.trains,
    required this.stationLabel,
    this.viewScale = 1.0,
    this.rotateToFit = true,
    this.proj,
    this.labelFontSize = 13,
    this.showStationNames = true,
    this.showPkTicks = true,
    this.waypoints = const [],
    this.bearingRad = 0,
    this.tracks = const [],
    this.visibleWorldRect,
  });

  static const Color neonGreen = Color(0xFF39FF14);
  static const Color neonRed = Color(0xFFFF1744);
  static const Color youBlue = Color(0xFF2196F3);

  /// GPS signal-quality buckets (accessibility-checked against black;
  /// thresholds follow OpenTracks' accuracy gate and map-app conventions):
  ///  excellent ≤ 10 m (cyan), good ≤ 25 m (green), fair ≤ 60 m (amber),
  ///  poor > 60 m (red), unknown (gray). Shared by the live + watch screens.
  static Color signalColor(double accM) {
    if (accM <= 0) return const Color(0xFF9E9E9E);
    if (accM <= 10) return const Color(0xFF00E5FF);
    if (accM <= 25) return const Color(0xFF00E676);
    if (accM <= 60) return const Color(0xFFFFAB00);
    return const Color(0xFFFF5252);
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Transparent canvas: the host screen paints the black background (and
    // the faint red neon watermark) UNDER this painter — the watermark must
    // show through. Both hosts (main + watch screens) are black.
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.transparent);
    if (corridor.coords.length < 2) return;

    final p = proj ??
        CorridorProjection.build(corridor, size, 46, trains,
            rotateToFit: rotateToFit);
    if (p.line.length < 2) return;

    _paintRail(canvas, p, corridor);
    if (showPkTicks) _paintPkTicks(canvas, p, corridor);
    if (showStationNames) _paintStations(canvas, p);
    if (tracks.isNotEmpty) _paintTracks(canvas, p);
    if (waypoints.isNotEmpty) _paintWaypoints(canvas, p);
    _paintTrains(canvas, p, corridor);
  }

  /// Paints [tp] with its top-left at [topLeft] (world canvas coordinates)
  /// counter-rotated by the map bearing around [anchor], so the text stays
  /// screen-horizontal while the map rotates (Google-Maps label practice).
  /// The offset between anchor and text keeps rotating WITH the map, so a
  /// label placed "above" its station stays above it at any bearing.
  void _paintUpright(
      Canvas canvas, Offset anchor, Offset topLeft, TextPainter tp) {
    if (bearingRad == 0) {
      tp.paint(canvas, topLeft);
      return;
    }
    canvas.save();
    canvas.translate(anchor.dx, anchor.dy);
    canvas.rotate(-bearingRad);
    canvas.translate(-anchor.dx, -anchor.dy);
    tp.paint(canvas, topLeft);
    canvas.restore();
  }

  /// v1.4.5: the rail is drawn as TWO thin dashed lines — the classic
  /// railway-map symbol — instead of the old wide neon band. The pair stays
  /// readable at every zoom (a few screen pixels apart at the full-line view,
  /// growing gently with the zoom) while leaving the rest of the canvas free,
  /// so reference pins can be dropped right beside the line and the map can
  /// be filled in street by street. A faint glow keeps the neon identity.
  void _paintRail(
      Canvas canvas, CorridorProjection proj, CorridorData c) {
    final vs = viewScale.clamp(1.0, maxViewScale).toDouble();
    // On-screen separation between the two rails (px): ~4 px zoomed out,
    // ~10 px at 16x, capped so a deep zoom never turns into a band again.
    final sepPx = (4.0 + 1.7 * math.sqrt(math.max(0.0, vs - 1.0)))
        .clamp(4.0, 22.0)
        .toDouble();
    final halfGap = sepPx / (2.0 * vs); // world units
    final left = _offsetPolyline(proj.line, halfGap);
    final right = _offsetPolyline(proj.line, -halfGap);
    final cum = c.cumDistM;

    final glow = Paint()
      ..color = neonGreen.withValues(alpha: 0.14)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5.5 / vs
      ..strokeCap = StrokeCap.round
      ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 4.0 / vs);
    final core = Paint()
      ..color = neonGreen
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6 / vs
      ..strokeCap = StrokeCap.round;

    final visible = visibleWorldRect?.inflate(14.0 / vs);
    _dashedPolyline(canvas, left, cum, vs, proj.scale, glow,
        dashPx: 9, gapPx: 6, visible: visible);
    _dashedPolyline(canvas, right, cum, vs, proj.scale, glow,
        dashPx: 9, gapPx: 6, visible: visible);
    _dashedPolyline(canvas, left, cum, vs, proj.scale, core,
        dashPx: 9, gapPx: 6, visible: visible);
    _dashedPolyline(canvas, right, cum, vs, proj.scale, core,
        dashPx: 9, gapPx: 6, visible: visible);
    _paintDirectionChevrons(canvas, proj, c, vs, sepPx);
  }

  /// Straight dashed polyline with a GLOBAL dash phase: the pattern is
  /// computed in world metres from the corridor's cumulative distances, so
  /// dashes flow continuously across segment joints. Segments outside
  /// [visible] are skipped — at deep zoom only a few hundred metres of rail
  /// are on screen, so this keeps the painter cheap while panning.
  void _dashedPolyline(Canvas canvas, List<Offset> pts, List<double> cumM,
      double vs, double scale, Paint paint,
      {required double dashPx,
      required double gapPx,
      Rect? visible}) {
    if (pts.length < 2 || cumM.length < 2 || scale <= 0 || vs <= 0) return;
    final periodM = (dashPx + gapPx) / (vs * scale);
    final dashM = dashPx / (vs * scale);
    if (periodM <= 0 || !periodM.isFinite) return;
    final path = Path();
    final n = math.min(pts.length, cumM.length) - 1;
    for (var i = 0; i < n; i++) {
      final a = pts[i], b = pts[i + 1];
      if (visible != null && !Rect.fromPoints(a, b).overlaps(visible)) {
        continue;
      }
      final m0 = cumM[i], m1 = cumM[i + 1];
      final segLen = m1 - m0;
      if (segLen <= 0) continue;
      // First dash that starts at or after this segment's beginning.
      var start = (m0 / periodM).ceil() * periodM;
      if (start < m0) start += periodM;
      while (start < m1) {
        final end = math.min(start + dashM, m1);
        final t0 = ((start - m0) / segLen).clamp(0.0, 1.0).toDouble();
        final t1 = ((end - m0) / segLen).clamp(0.0, 1.0).toDouble();
        if (t1 > t0) {
          final p0 = Offset.lerp(a, b, t0)!;
          final p1 = Offset.lerp(a, b, t1)!;
          path.moveTo(p0.dx, p0.dy);
          path.lineTo(p1.dx, p1.dy);
        }
        start += periodM;
      }
    }
    canvas.drawPath(path, paint);
  }

  /// Parallel offset of a polyline by [gap] world units (miter-limited), used
  /// to derive the two rails from the corridor centreline.
  List<Offset> _offsetPolyline(List<Offset> pts, double gap) {
    final out = <Offset>[];
    for (var i = 0; i < pts.length; i++) {
      Offset? n;
      if (i == 0) {
        n = _unitNormal(pts[1] - pts[0]);
      } else if (i == pts.length - 1) {
        n = _unitNormal(pts[i] - pts[i - 1]);
      } else {
        final n0 = _unitNormal(pts[i] - pts[i - 1]);
        final n1 = _unitNormal(pts[i + 1] - pts[i]);
        if (n0 != null && n1 != null) {
          var m = n0 + n1;
          if (m.distance > 1e-9) {
            m = m / m.distance;
            final cosHalf = m.dx * n0.dx + m.dy * n0.dy;
            final miter = cosHalf > 0.35 ? 1.0 / cosHalf : 2.8;
            n = m * miter.clamp(1.0, 2.8);
          } else {
            n = n0; // 180° turn — fall back to the incoming normal
          }
        } else {
          n = n0 ?? n1;
        }
      }
      out.add(pts[i] + (n ?? Offset.zero) * gap);
    }
    return out;
  }

  Offset? _unitNormal(Offset d) {
    if (d.distance < 1e-9) return null;
    return Offset(-d.dy, d.dx) / d.distance;
  }

  /// Direction-of-travel chevrons — small arrows in the gap BETWEEN the two
  /// rails, always pointing toward INCREASING PK (Réghaïa → Tadjenanet,
  /// eastbound). Only shown once the rail pair is wide enough to host them
  /// (deep zoom); sized and spaced in screen pixels so density stays sane.
  void _paintDirectionChevrons(Canvas canvas, CorridorProjection proj,
      CorridorData c, double vs, double sepPx) {
    if (proj.scale <= 0 || sepPx < 7.0) return; // too tight to read
    final halfPx = math.min(3.0, sepPx * 0.38);
    final halfW = halfPx / vs; // world units
    final spacingScreen = math.max(90.0, sepPx * 5.0);
    final spacingM = spacingScreen / (proj.scale * vs);
    if (spacingM <= 0 || !spacingM.isFinite) return;
    if (c.lengthM / spacingM > 600) return; // safety cap
    final visible = visibleWorldRect?.inflate(20.0 / vs);
    final paint = Paint()
      ..color = neonGreen.withValues(alpha: 0.55)
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.0, halfPx * 0.28) / vs
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (double m = spacingM; m < c.lengthM; m += spacingM) {
      final pt = proj.posTangentOfPk(c, m);
      if (pt == null) continue;
      final (p, u) = pt;
      if (visible != null && !visible.contains(p)) continue;
      final n = Offset(-u.dy, u.dx);
      final tip = p + u * (halfW * 0.9);
      final back = p - u * (halfW * 0.9);
      canvas.drawPath(
        Path()
          ..moveTo((back + n * halfW).dx, (back + n * halfW).dy)
          ..lineTo(tip.dx, tip.dy)
          ..lineTo((back - n * halfW).dx, (back - n * halfW).dy),
        paint,
      );
    }
  }

  void _paintPkTicks(Canvas canvas, CorridorProjection proj, CorridorData c) {
    final vs = viewScale.clamp(1.0, maxViewScale).toDouble();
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
                fontSize: 9 / vs,
                color: Colors.green.shade200.withValues(alpha: 0.8),
                fontFamily: 'monospace')),
        textDirection: TextDirection.ltr,
      )..layout();
      _paintUpright(
          canvas,
          p,
          p.translate(-tp.width / 2, -tickLen - 3.0 / vs - tp.height),
          tp);
    }
  }

  void _paintStations(Canvas canvas, CorridorProjection proj) {
    final vs = viewScale.clamp(1.0, maxViewScale).toDouble();
    final n = math.min(corridor.stations.length, proj.stations.length);
    // Greedy collision culling: place labels in PK order, trying a few
    // offsets per station; skip the text (keep the dot) when nothing fits.
    // Zooming spreads the geometry apart while labels stay constant-size,
    // so more labels appear naturally as you zoom in.
    final placed = <Rect>[];
    final dotR = 3.6 / vs;
    final ringR = 8.0 / vs;
    final d1 = 18.0 / vs;
    final d2 = 36.0 / vs;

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
                fontWeight: FontWeight.w600,
                height: 1.15,
                color: Colors.white.withValues(alpha: 0.98))),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 190 / vs);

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
      // Map-label halo (OSM/Mapbox practice): a dark stroke pass under the
      // white fill keeps the name readable over the neon band and any
      // geometry beneath it.
      final halo = TextPainter(
        text: TextSpan(
            text: stationLabel(s),
            style: TextStyle(
                fontSize: labelFontSize / vs,
                fontWeight: FontWeight.w600,
                height: 1.15,
                foreground: Paint()
                  ..color = Colors.black.withValues(alpha: 0.85)
                  ..strokeWidth = 2.6 / vs
                  ..style = PaintingStyle.stroke
                  ..strokeJoin = StrokeJoin.round)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 190 / vs);
      _paintUpright(canvas, p, Offset(dx, chosenTop), halo);
      _paintUpright(canvas, p, Offset(dx, chosenTop), tp);
    }
  }

  /// v1.3.8 "pro map": user reference points — amber map-pin teardrops
  /// with an upright haloed name label. The PIN is kept upright by
  /// counter-rotating it with the map bearing (a pin always points DOWN at
  /// its exact spot, whatever the bearing); the label uses [_paintUpright].
  void _paintWaypoints(Canvas canvas, CorridorProjection proj) {
    final vs = viewScale.clamp(1.0, maxViewScale).toDouble();
    const pinColor = Color(0xFFFFC107); // amber — distinct from rail/dots
    const holeColor = Color(0xFF241A00);
    for (final w in waypoints) {
      final tip = proj.posOfLatLng(w.lat, w.lon);
      final r = 6.0 / vs;
      final pinH = 14.0 / vs;
      final head = Offset(tip.dx, tip.dy - pinH);

      canvas.save();
      if (bearingRad != 0) {
        canvas.translate(tip.dx, tip.dy);
        canvas.rotate(-bearingRad);
        canvas.translate(-tip.dx, -tip.dy);
      }
      // Teardrop: tail triangle + head circle + dark hole + light ring.
      canvas.drawPath(
        Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(head.dx - r * 0.68, head.dy + r * 0.68)
          ..lineTo(head.dx + r * 0.68, head.dy + r * 0.68)
          ..close(),
        Paint()..color = pinColor,
      );
      canvas.drawCircle(head, r, Paint()..color = pinColor);
      canvas.drawCircle(
          head,
          r,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.3 / vs);
      canvas.drawCircle(head, r * 0.42, Paint()..color = holeColor);
      canvas.restore();

      final style = TextStyle(
          fontSize: labelFontSize / vs,
          fontWeight: FontWeight.w700,
          height: 1.15,
          color: pinColor);
      final tp = TextPainter(
        text: TextSpan(text: w.name, style: style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 190 / vs);
      final halo = TextPainter(
        text: TextSpan(
            text: w.name,
            style: style.copyWith(
                foreground: Paint()
                  ..color = Colors.black.withValues(alpha: 0.85)
                  ..strokeWidth = 2.6 / vs
                  ..style = PaintingStyle.stroke
                  ..strokeJoin = StrokeJoin.round)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: 190 / vs);
      final topLeft = Offset(
          tip.dx - tp.width / 2, head.dy - r - 3.0 / vs - tp.height);
      _paintUpright(canvas, tip, topLeft, halo);
      _paintUpright(canvas, tip, topLeft, tp);
    }
  }

  /// v1.4.5: recorded GPS tracks — a thin glowing polyline per track (the
  /// recording one is brighter and thicker), with a green start dot and a
  /// red end dot so the direction of the recorded trip is obvious. Drawn
  /// BEFORE the trains so the live position marker always sits on top.
  void _paintTracks(Canvas canvas, CorridorProjection proj) {
    final vs = viewScale.clamp(1.0, maxViewScale).toDouble();
    for (final t in tracks) {
      if (t.points.length < 2) continue;
      final path = Path();
      Offset? first;
      Offset? last;
      for (var i = 0; i < t.points.length; i++) {
        final pt = t.points[i];
        if (pt.length < 2) continue;
        final p = proj.posOfLatLng(pt[0], pt[1]);
        first ??= p;
        last = p;
        if (i == 0) {
          path.moveTo(p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
      }
      if (first == null || last == null) continue;
      canvas.drawPath(
        path,
        Paint()
          ..color = t.color.withValues(alpha: t.active ? 0.30 : 0.18)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (t.active ? 9.0 : 7.0) / vs
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 5 / vs),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = t.color.withValues(alpha: t.active ? 1.0 : 0.80)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (t.active ? 2.8 : 1.9) / vs
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
      // Start (green) and end (red) markers: reading order of the trip.
      canvas.drawCircle(
          first,
          3.4 / vs,
          Paint()
            ..color = const Color(0xFF00E676)
            ..strokeWidth = 1.2 / vs
            ..style = PaintingStyle.stroke);
      canvas.drawCircle(
          first, 1.4 / vs, Paint()..color = const Color(0xFF00E676));
      canvas.drawCircle(
          last,
          t.active ? 4.6 / vs : 3.4 / vs,
          Paint()
            ..color = CorridorPainter.neonRed
            ..strokeWidth = 1.4 / vs
            ..style = PaintingStyle.stroke);
      canvas.drawCircle(
          last,
          t.active ? 2.0 / vs : 1.4 / vs,
          Paint()..color = CorridorPainter.neonRed);
    }
  }

  void _paintTrains(
      Canvas canvas, CorridorProjection proj, CorridorData c) {
    final vs = viewScale.clamp(1.0, maxViewScale).toDouble();
    final viewRect = Offset.zero & proj.size;
    const edgeMargin = 18.0;
    for (final t in trains) {
      // Signal-quality color + staleness fade (pale when no update came).
      final dotColor = t.color ?? (t.trusted ? neonRed : youBlue);
      final op = t.opacity.clamp(0.25, 1.0).toDouble();
      final rawP = (t.rawLat != null && t.rawLon != null)
          ? proj.posOfLatLng(t.rawLat!, t.rawLon!)
          : null;

      // Shared marker geometry: the marker lives at the RAW GPS position
      // (exact location, not necessarily on the rail), clamped to the
      // canvas edge when far outside, and rotated by the movement heading.
      final railAt = proj.posOfPk(c, t.pkM);
      final markerAt = rawP ?? railAt;
      if (markerAt == null) continue;
      final inside = viewRect.contains(markerAt);
      final p = inside
          ? markerAt
          : Offset(
              markerAt.dx
                  .clamp(edgeMargin,
                      math.max(edgeMargin, viewRect.right - edgeMargin))
                  .toDouble(),
              markerAt.dy
                  .clamp(edgeMargin,
                      math.max(edgeMargin, viewRect.bottom - edgeMargin))
                  .toDouble(),
            );
      final angle = _markerAngle(t, proj, c);

      if (!t.trusted) {
        // OFF-TRACK / LOW-ACCURACY / warm-up: show the REAL position as a
        // "you are here" marker, even when it is kilometres outside the
        // rail. The marker must NEVER disappear: when the raw fix falls
        // outside the canvas, it is clamped to the nearest edge with a
        // direction chevron pointing at the true position.
        final acc = (t.accuracyM ?? 0).clamp(0, 400).toDouble();
        final r = (acc * proj.scale).clamp(6.0, 60.0).toDouble();
        canvas.drawCircle(
            p, r, Paint()..color = dotColor.withValues(alpha: 0.10 * op));
        canvas.drawCircle(
            p,
            r,
            Paint()
              ..color = dotColor.withValues(alpha: 0.8 * op)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4 / vs);
        if (inside) {
          // Dashed connector toward the nearest rail point (when anchored).
          if (t.hasAnchor) {
            final anchor = proj.posOfPk(c, t.pkM);
            if (anchor != null) {
              _drawDashedLine(
                canvas,
                markerAt,
                anchor,
                Paint()
                  ..color = dotColor.withValues(alpha: 0.75 * op)
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = 1.2 / vs,
                dash: 7 / vs,
                gap: 6 / vs,
              );
            }
          }
        } else {
          // Off-canvas: dashed stub + chevron toward the true position.
          final dir = markerAt - p;
          final d = dir.distance;
          if (d > 1) {
            final u = dir / d;
            _drawDashedLine(
              canvas,
              p,
              p + u * 34.0,
              Paint()
                ..color = dotColor.withValues(alpha: 0.75 * op)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 1.4 / vs,
              dash: 5 / vs,
              gap: 4 / vs,
            );
            _drawChevron(canvas, p + u * 40.0, u, dotColor, vs, op);
          }
        }
        // The marker itself: compass-rotated arrow, constant screen size.
        _drawHeadingMarker(canvas, p, angle, dotColor, vs, op);
        if (t.stale) {
          _drawStaleRing(canvas, p, 10.5 / vs, vs, op);
        }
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
              ..color = dotColor.withValues(alpha: 0.22 * op)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4 / vs);
        // Faint dashed tie between the EXACT position and the rail anchor
        // (the PK value lives on that anchor, not on the raw marker).
        if ((rawP - snapped).distance > 2) {
          _drawDashedLine(
            canvas,
            rawP,
            snapped,
            Paint()
              ..color = dotColor.withValues(alpha: 0.45 * op)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.0 / vs,
            dash: 4 / vs,
            gap: 4 / vs,
          );
        }
      }

      // Rail anchor dot: where the snap engine seats the train on the line.
      canvas.drawCircle(snapped, 3.2 / vs,
          Paint()..color = dotColor.withValues(alpha: 0.6 * op));
      canvas.drawCircle(
          snapped,
          3.2 / vs,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.7 * op)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.9 / vs);

      // Main marker at the EXACT raw GPS position (never forced onto the
      // rail), compass-rotated with the movement heading. Color reflects
      // the GPS signal quality and fades (pale) when no update arrives.
      canvas.drawCircle(
          p,
          16 / vs,
          Paint()
            ..color = dotColor.withValues(alpha: 0.35 * op)
            ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 10 / vs));
      _drawHeadingMarker(canvas, p, angle, dotColor, vs, op);
      if (t.stale) {
        _drawStaleRing(canvas, p, 12.5 / vs, vs, op);
      }

      if (t.label.isNotEmpty) {
        final style = TextStyle(
            fontSize: 13 / vs,
            color: dotColor.withValues(alpha: math.max(0.35, op)),
            fontFamily: 'monospace',
            fontWeight: FontWeight.bold);
        final tp = TextPainter(
          text: TextSpan(text: t.label, style: style),
          textDirection: TextDirection.ltr,
        )..layout();
        final halo = TextPainter(
          text: TextSpan(
              text: t.label,
              style: style.copyWith(
                  foreground: Paint()
                    ..color = Colors.black.withValues(alpha: 0.8)
                    ..strokeWidth = 2.2 / vs
                    ..style = PaintingStyle.stroke
                    ..strokeJoin = StrokeJoin.round)),
          textDirection: TextDirection.ltr,
        )..layout();
        final lp = p.translate(-tp.width / 2, -tp.height - 18 / vs);
        _paintUpright(canvas, p, lp, halo);
        _paintUpright(canvas, p, lp, tp);
      }
    }
  }

  /// Marker rotation: geographic movement heading mapped through the
  /// projection (compass-arrow); falls back to the snap engine's discrete
  /// direction along the track tangent (watch-mode dots carry only that).
  double? _markerAngle(TrainDot t, CorridorProjection proj, CorridorData c) {
    if (t.headingDeg != null) return proj.headingToCanvasAngle(t.headingDeg!);
    if (t.direction == 'eastbound' || t.direction == 'westbound') {
      final pt = proj.posTangentOfPk(c, t.pkM);
      if (pt != null) {
        final (_, tangent) = pt;
        final u = t.direction == 'westbound' ? -tangent : tangent;
        return math.atan2(u.dy, u.dx);
      }
    }
    return null;
  }

  /// Navigation-style location marker (Google-Maps blue-arrow practice):
  /// a compass arrow that ROTATES with the movement heading. Without a
  /// heading (never moved / stopped at cold start) it degrades to the
  /// classic dot + white ring.
  void _drawHeadingMarker(Canvas canvas, Offset p, double? angle,
      Color color, double vs, double op) {
    if (angle == null) {
      canvas.drawCircle(
          p, 8 / vs, Paint()..color = color.withValues(alpha: 0.30 * op));
      canvas.drawCircle(
          p, 6.5 / vs, Paint()..color = color.withValues(alpha: op));
      canvas.drawCircle(
          p,
          6.5 / vs,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.9 * op)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8 / vs);
      return;
    }
    final cos = math.cos(angle), sin = math.sin(angle);
    Offset rot(Offset v) =>
        Offset(v.dx * cos - v.dy * sin, v.dx * sin + v.dy * cos);
    final r = 10.5 / vs;
    final tip = rot(Offset(r, 0));
    final bl = rot(Offset(-r * 0.72, r * 0.66));
    final notch = rot(Offset(-r * 0.40, 0));
    final br = rot(Offset(-r * 0.72, -r * 0.66));
    final arrow = Path()
      ..moveTo(p.dx + tip.dx, p.dy + tip.dy)
      ..lineTo(p.dx + bl.dx, p.dy + bl.dy)
      ..lineTo(p.dx + notch.dx, p.dy + notch.dy)
      ..lineTo(p.dx + br.dx, p.dy + br.dy)
      ..close();
    canvas.drawPath(arrow, Paint()..color = color.withValues(alpha: op));
    canvas.drawPath(
      arrow,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.9 * op)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 / vs
        ..strokeJoin = StrokeJoin.round,
    );
  }

  /// Dashed staleness ring (Google-Maps "old location" look).
  void _drawStaleRing(
      Canvas canvas, Offset c, double r, double vs, double op) {
    final paint = Paint()
      ..color = Colors.grey.withValues(alpha: 0.8 * op)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4 / vs;
    final path = Path()..addOval(Rect.fromCircle(center: c, radius: r));
    for (final m in path.computeMetrics()) {
      var dist = 0.0;
      while (dist < m.length) {
        final end = math.min(dist + 4 / vs, m.length);
        canvas.drawPath(m.extractPath(dist, end), paint);
        dist = end + 3.5 / vs;
      }
    }
  }

  /// Small chevron arrow pointing along [u] (used by the edge-clamped
  /// off-canvas marker to point at the true GPS position).
  void _drawChevron(Canvas canvas, Offset tip, Offset u, Color color,
      double vs, double op) {
    // perpendicular
    final per = Offset(-u.dy, u.dx);
    final a = tip - u * (7.0 / vs) + per * (5.0 / vs);
    final b = tip - u * (7.0 / vs) - per * (5.0 / vs);
    final paint = Paint()
      ..color = color.withValues(alpha: 0.9 * op)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0 / vs
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawLine(a, tip, paint);
    canvas.drawLine(tip, b, paint);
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
          old.trains[i].hasAnchor != trains[i].hasAnchor ||
          old.trains[i].color != trains[i].color ||
          old.trains[i].opacity != trains[i].opacity ||
          old.trains[i].fresh != trains[i].fresh ||
          old.trains[i].stale != trains[i].stale ||
          old.trains[i].direction != trains[i].direction ||
          old.trains[i].headingDeg != trains[i].headingDeg) {
        return true;
      }
    }
    return old.corridor != corridor ||
        old.viewScale != viewScale ||
        old.rotateToFit != rotateToFit ||
        old.proj != proj ||
        old.labelFontSize != labelFontSize ||
        old.showStationNames != showStationNames ||
        old.showPkTicks != showPkTicks ||
        old.bearingRad != bearingRad ||
        old.visibleWorldRect != visibleWorldRect ||
        !_sameTracks(old.tracks, tracks) ||
        !listEquals(old.waypoints, waypoints);
  }

  /// Track lists are rebuilt on every camera frame; compare by identity of
  /// the point lists (the recorder reuses its list until a point is added).
  static bool _sameTracks(List<MapTrack> a, List<MapTrack> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id ||
          a[i].color != b[i].color ||
          a[i].active != b[i].active ||
          !identical(a[i].points, b[i].points)) {
        return false;
      }
    }
    return true;
  }
}
