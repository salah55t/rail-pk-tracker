// ignore_for_file: deprecated_member_use

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rail_pk_tracker/models/corridor.dart';
import 'package:rail_pk_tracker/ui/corridor_painter.dart';

/// Loads the REAL OSM corridor assets (same loader as corridor_test.dart).
CorridorData loadReal() {
  final geo = jsonDecode(File('assets/reghaia_tadjenanet_rail.geojson')
      .readAsStringSync()) as Map<String, dynamic>;
  final st =
      jsonDecode(File('assets/stations.json').readAsStringSync())
          as Map<String, dynamic>;
  final f = geo['features'][0] as Map<String, dynamic>;
  final props = f['properties'] as Map<String, dynamic>;
  final coords = (f['geometry']['coordinates'] as List)
      .map((e) => [(e as List)[1] as double, e[0] as double])
      .toList();
  final cum =
      (props['cum_dist_m'] as List).map((e) => (e as num).toDouble()).toList();
  return CorridorData.build(
    coords: coords,
    cum: cum,
    stations: (st['stations'] as List)
        .map((e) => Station.fromJson(e as Map<String, dynamic>))
        .toList(),
    generatedAtUtc: props['generated_at_utc'] as String,
    source: props['source'] as String,
  );
}

void main() {
  late CorridorData c;
  setUpAll(() => c = loadReal());

  group('CorridorProjection strip orientation', () {
    test('portrait viewport rotates the line to run top→bottom', () {
      final proj = CorridorProjection.build(
          c, const Size(400, 900), 46, const []);
      expect(proj.rotated, isTrue);
      // PK 0 (Réghaïa) starts at the TOP, Tadjenanet at the BOTTOM.
      expect(proj.line.first.dy, lessThan(proj.line.last.dy));
      // The strip fills the vertical space instead of a thin band.
      final spanY = proj.line.last.dy - proj.line.first.dy;
      expect(spanY, greaterThan(400));
    });

    test('landscape viewport keeps the natural (non-rotated) orientation',
        () {
      final proj = CorridorProjection.build(
          c, const Size(900, 400), 46, const []);
      expect(proj.rotated, isFalse);
      // West (Réghaïa) on the left, east (Tadjenanet) on the right.
      expect(proj.line.first.dx, lessThan(proj.line.last.dx));
    });

    test('rotateToFit:false forces the north-up view even in portrait', () {
      final proj = CorridorProjection.build(
          c, const Size(400, 900), 46, const [],
          rotateToFit: false);
      expect(proj.rotated, isFalse);
    });

    test('strip orientation yields a strictly larger fit scale', () {
      final strip = CorridorProjection.build(
          c, const Size(400, 900), 46, const []);
      final northUp = CorridorProjection.build(
          c, const Size(400, 900), 46, const [],
          rotateToFit: false);
      expect(strip.scale, greaterThan(northUp.scale));
    });

    test('posOfPk maps chainage onto the drawn line ends and monotonic axis',
        () {
      final proj = CorridorProjection.build(
          c, const Size(400, 900), 46, const []);
      final p0 = proj.posOfPk(c, 0)!;
      final pEnd = proj.posOfPk(c, c.lengthM)!;
      expect((p0 - proj.line.first).distance, lessThan(2.0));
      expect((pEnd - proj.line.last).distance, lessThan(2.0));
      final pMid = proj.posOfPk(c, c.lengthM / 2)!;
      expect(pMid.dy, greaterThan(p0.dy));
      expect(pMid.dy, lessThan(pEnd.dy));
    });

    test('posOfLatLng maps a raw fix through the same fit (rotation incl.)',
        () {
      final proj = CorridorProjection.build(
          c, const Size(400, 900), 46, const []);
      final st = c.stations.first; // Réghaïa sits at PK 0
      final raw = proj.posOfLatLng(st.lat, st.lon);
      final snapped = proj.posOfPk(c, 0)!;
      expect((raw - snapped).distance, lessThan(10.0));
    });
  });

  group('CorridorProjection inverse mapping (v1.3.8 long-press pins)', () {
    test('latLngOfPos round-trips posOfLatLng — strip projection', () {
      final proj = CorridorProjection.build(
          c, const Size(400, 900), 46, const []);
      expect(proj.rotated, isTrue);
      for (final st in c.stations) {
        final canvas = proj.posOfLatLng(st.lat, st.lon);
        final back = proj.latLngOfPos(canvas);
        expect(back, isNotNull);
        final (lat, lon) = back!;
        expect(lat, closeTo(st.lat, 1e-6), reason: st.name);
        expect(lon, closeTo(st.lon, 1e-6), reason: st.name);
      }
    });

    test('latLngOfPos round-trips posOfLatLng — north-up projection', () {
      final proj = CorridorProjection.build(
          c, const Size(900, 400), 46, const [],
          rotateToFit: false);
      expect(proj.rotated, isFalse);
      // A point FAR OFF the rail (a reference pin kilometres away) must map
      // back to the same coordinates — the whole point of the inverse.
      const lat = 36.90, lon = 2.90; // ~30 km south of the corridor start
      final canvas = proj.posOfLatLng(lat, lon);
      final back = proj.latLngOfPos(canvas)!;
      expect(back.$1, closeTo(lat, 1e-6));
      expect(back.$2, closeTo(lon, 1e-6));
    });
  });
}
