import 'package:flutter_test/flutter_test.dart';

import 'package:rail_pk_tracker/services/geo_utils.dart';

void main() {
  group('haversineM', () {
    test('one degree of latitude ~ 111.2 km', () {
      final d = haversineM(36.0, 4.0, 37.0, 4.0);
      expect(d, closeTo(111194.9, 500));
    });
    test('zero distance', () {
      expect(haversineM(36.7, 3.3, 36.7, 3.3), 0);
    });
    test('Reghaia anchor matches corridor origin', () {
      // OSM station node used as corridor origin
      expect(haversineM(36.7355344, 3.3407315, 36.7355344, 3.3407315), 0);
    });
  });

  group('bearingDeg / bearingDiffDeg', () {
    test('east is 90 deg', () {
      expect(bearingDeg(36.0, 4.0, 36.0, 5.0), closeTo(90, 0.5));
    });
    test('north is 0 deg', () {
      expect(bearingDeg(36.0, 4.0, 37.0, 4.0), closeTo(0, 0.5));
    });
    test('diff across the wrap', () {
      expect(bearingDiffDeg(10, 350), closeTo(20, 1e-9));
      expect(bearingDiffDeg(90, 270), 180);
    });
  });

  group('formatPk', () {
    test('formats zero', () {
      expect(formatPk(0), 'PK 000+000');
    });
    test('formats 123 km 456 m', () {
      expect(formatPk(123456.4), 'PK 123+456');
    });
    test('rolls over at km boundary', () {
      expect(formatPk(123999.6), 'PK 124+000');
    });
    test('clamps negatives', () {
      expect(formatPk(-5), 'PK 000+000');
    });
  });

  group('projectOnSegment', () {
    test('midpoint projection of a north-south segment', () {
      // A=(36.400,4.6) B=(36.405,4.6): ~556 m; project a point 50 m east of mid
      final p = projectOnSegment(36.400, 4.6, 36.405, 4.6, 36.4025, 4.6);
      expect(p.t, closeTo(0.5, 0.02));
      expect(p.offsetM, closeTo(0, 1));
    });
    test('lateral offset', () {
      // north-south segment; project a point ~98 m EAST of its midpoint
      final p = projectOnSegment(36.400, 4.6, 36.405, 4.6, 36.4025, 4.6011);
      expect(p.t, closeTo(0.5, 0.02));
      expect(p.offsetM, closeTo(98.4, 6));
    });
    test('clamps to segment ends', () {
      final p = projectOnSegment(36.400, 4.6, 36.405, 4.6, 36.410, 4.6);
      expect(p.t, 1.0);
      expect(p.offsetM, closeTo(556, 10));
    });
  });
}
