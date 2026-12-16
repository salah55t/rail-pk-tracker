/// Geometry helpers shared by the snapping engine and the corridor model.
/// All math must match tools/build_corridor.py (R = 6371000 m).
library;

import 'dart:math' as math;

const double earthRadiusM = 6371000.0;

/// Great-circle distance in meters.
double haversineM(double lat1, double lon1, double lat2, double lon2) {
  final p1 = _rad(lat1);
  final p2 = _rad(lat2);
  final dp = p2 - p1;
  final dl = _rad(lon2 - lon1);
  final a = math.sin(dp / 2) * math.sin(dp / 2) +
      math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
  return 2 * earthRadiusM * math.asin(math.sqrt(a));
}

/// Initial bearing in degrees [0, 360).
double bearingDeg(double lat1, double lon1, double lat2, double lon2) {
  final p1 = _rad(lat1);
  final p2 = _rad(lat2);
  final dl = _rad(lon2 - lon1);
  final y = math.sin(dl) * math.cos(p2);
  final x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl);
  final b = math.atan2(y, x);
  return (b * 180 / math.pi + 360) % 360;
}

/// Absolute angular difference between two bearings, in [0, 180].
double bearingDiffDeg(double a, double b) {
  final d = ((a - b).abs()) % 360;
  return d > 180 ? 360 - d : d;
}

/// Circular mean of a list of bearings (degrees). Empty list -> null.
double? meanBearingDeg(List<double> bearings) {
  if (bearings.isEmpty) return null;
  double x = 0, y = 0;
  for (final b in bearings) {
    final r = b * math.pi / 180.0;
    x += math.cos(r);
    y += math.sin(r);
  }
  if (x == 0 && y == 0) return null;
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

/// Formats a chainage in meters as "PK 123+456" (kilometers + meters within km).
String formatPk(double meters) {
  final m = meters < 0 ? 0 : meters;
  final km = m ~/ 1000;
  final rem = (m - km * 1000).round();
  final kmSafe = rem >= 1000 ? km + 1 : km;
  final remSafe = rem >= 1000 ? 0 : rem;
  return 'PK ${kmSafe.toString().padLeft(3, '0')}+${remSafe.toString().padLeft(3, '0')}';
}

/// Result of projecting point P onto segment A-B in a local equirectangular
/// frame. [t] is the normalized position along the segment, [offsetM] the
/// perpendicular distance in meters. (ax,bx / px are latitudes; ay,by / py
/// are longitudes — matches tools/build_corridor.py.)
Projection projectOnSegment(double ax, double ay, double bx, double by, double px, double py) {
  final cosMid = math.cos(_rad((ax + bx) / 2)); // latitude midpoint scaling
  final axp = _rad(ay) * cosMid, ayp = _rad(ax);
  final bxp = _rad(by) * cosMid, byp = _rad(bx);
  final pxp = _rad(py) * cosMid, pyp = _rad(px);
  final dx = bxp - axp, dy = byp - ayp;
  final dd = dx * dx + dy * dy;
  final t = dd == 0 ? 0.0 : ((pxp - axp) * dx + (pyp - ayp) * dy) / dd;
  final tc = t < 0 ? 0.0 : (t > 1 ? 1.0 : t);
  final cx = axp + tc * dx, cy = ayp + tc * dy;
  final offMeters = math.sqrt((pxp - cx) * (pxp - cx) + (pyp - cy) * (pyp - cy)) * earthRadiusM;
  return Projection(t: tc, offsetM: offMeters);
}

double _rad(double d) => d * math.pi / 180.0;

class Projection {
  final double t;
  final double offsetM;
  const Projection({required this.t, required this.offsetM});
}
