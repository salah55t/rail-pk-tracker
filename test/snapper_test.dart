import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:rail_pk_tracker/models/corridor.dart';
import 'package:rail_pk_tracker/models/train_state.dart';
import 'package:rail_pk_tracker/services/snapper.dart';

/// Builds a synthetic straight corridor running south -> north (westbound is
/// decreasing PK, eastbound increasing PK) around lon 4.6, lat 36.40..36.50.
CorridorData syntheticCorridor() {
  final coords = <List<double>>[];
  for (var i = 0; i < 2000; i++) {
    coords.add([36.40 + i * 0.0005, 4.60]);
  }
  final cum = <double>[0.0];
  for (var i = 1; i < coords.length; i++) {
    final dLat = 0.0005;
    cum.add(cum.last + dLat * 111194.9);
  }
  return CorridorData.build(
    coords: coords,
    cum: cum,
    stations: const [],
    generatedAtUtc: 'test',
    source: 'synthetic',
  );
}

SnapFix fixAt(CorridorData c, double pk, {double acc = 8, double speedMs = 0, required int ts, double lateralM = 0, double alongM = 0}) {
  final ll = c.pkToLatLng(pk + alongM);
  // lateral offset is EAST-WEST (perpendicular to this north-south corridor)
  final dLon = lateralM / (111194.9 * math.cos(ll[0] * math.pi / 180));
  return SnapFix(
    lat: ll[0],
    lon: ll[1] + dLon,
    accuracyM: acc,
    speedMs: speedMs,
    timestampMs: ts,
  );
}

void main() {
  late CorridorData c;
  setUp(() => c = syntheticCorridor());

  test('cold start snap on track after 2 consecutive good fixes', () {
    final s = TrackSnapper(c);
    // Warm-up: the FIRST good fix only warms the lock up (never trust a
    // single first fix — FixFilter/OpenTracks practice), the second one
    // within the adaptive threshold completes the cold-start lock-in.
    final r1 = s.process(fixAt(c, 50000, ts: 1000));
    expect(r1.status, TrackStatus.noFix);
    expect(r1.info, 'warmup');
    // The raw position is already visible from the first fix.
    expect(r1.lastRawLat, isNot(0.0));
    final r2 = s.process(fixAt(c, 50000, ts: 2000));
    expect(r2.status, TrackStatus.onTrack);
    expect(r2.pkM, closeTo(50000, 30));
    expect(r2.info, 'cold_snap');
  });

  test('cold start warm-up resets when the second fix is out of threshold',
      () {
    final s = TrackSnapper(c);
    s.process(fixAt(c, 50000, ts: 1000)); // warmup
    final r = s.process(fixAt(c, 50000, ts: 2000, lateralM: 120)); // miss
    expect(r.status, isNot(TrackStatus.onTrack));
    expect(r.info, 'cold_miss');
    // a fresh pair of good fixes locks in afterwards
    s.process(fixAt(c, 50000, ts: 3000));
    final r2 = s.process(fixAt(c, 50000, ts: 4000));
    expect(r2.status, TrackStatus.onTrack);
    expect(r2.info, 'cold_snap');
  });

  test('cold start far off line does not snap', () {
    final s = TrackSnapper(c);
    final r = s.process(fixAt(c, 50000, ts: 1000, lateralM: 500));
    expect(r.status, isNot(TrackStatus.onTrack));
    expect(r.info, 'cold_miss');
  });

  test('cold start kilometres off line -> immediate OFF_TRACK, no fake PK',
      () {
    final s = TrackSnapper(c);
    // 5 km away from the line: the old engine returned pkM = 0 (fake
    // Réghaïa flash) and needed 3 strikes; now it is OFF_TRACK at once and
    // the reported PK is the NEAREST chainage, never 0.
    final r = s.process(fixAt(c, 50000, ts: 1000, lateralM: 5000));
    expect(r.status, TrackStatus.offTrack);
    expect(r.info, 'cold_far');
    expect(r.pkM, closeTo(50000, 60));
    expect(r.offsetM, greaterThan(2000));
  });

  test('off-track staleness degrades to NO_FIX after 120 s without fixes',
      () {
    final s = TrackSnapper(c);
    final r = s.process(fixAt(c, 50000, ts: 1000, lateralM: 5000));
    expect(r.status, TrackStatus.offTrack);
    final r2 = s.tick(1000 + 121000);
    expect(r2.status, TrackStatus.noFix);
    expect(r2.info, 'fix_lost');
  });

  test('accuracy gate rejects fixes over 50 m', () {
    final s = TrackSnapper(c);
    // warm-up + lock-in at PK 50000 first (2 consecutive fixes)
    s.process(fixAt(c, 50000, ts: 500));
    s.process(fixAt(c, 50000, ts: 800));
    final r = s.process(fixAt(c, 50100, ts: 2000, acc: 80));
    expect(r.status, TrackStatus.lowAccuracy);
    // rejected fix never moves the accepted chainage
    expect(r.pkM, closeTo(50000, 1e-6));
  });

  test('hysteresis: three consecutive out-of-threshold fixes -> OFF_TRACK', () {
    final s = TrackSnapper(c);
    // warm-up + lock-in before the strikes
    s.process(fixAt(c, 50000, ts: 500));
    s.process(fixAt(c, 50000, ts: 800));
    // physically consistent run: 10 m/s forward, drifting 60 m off the line
    final r1 = s.process(fixAt(c, 50010, ts: 2000, speedMs: 10, lateralM: 60));
    expect(r1.status, TrackStatus.onTrack, reason: 'first strike keeps ON_TRACK');
    final r2 = s.process(fixAt(c, 50020, ts: 3000, speedMs: 10, lateralM: 60));
    expect(r2.status, TrackStatus.onTrack);
    final r3 = s.process(fixAt(c, 50030, ts: 4000, speedMs: 10, lateralM: 60));
    expect(r3.status, TrackStatus.offTrack);
    expect(r3.info, 'out_of_threshold');
  });

  test('anti-jump rejects impossible PK change', () {
    final s = TrackSnapper(c);
    // warm-up + lock-in at PK 50000 first
    s.process(fixAt(c, 50000, ts: 500));
    s.process(fixAt(c, 50000, ts: 800));
    // 0 m/s but 2000 m PK jump in 1 s (inside the +-2 km search window)
    final r = s.process(fixAt(c, 52000, ts: 2000, lateralM: 5));
    expect(r.info, 'anti_jump');
    expect(r.pkM, closeTo(50000, 1e-6));
  });

  test('bearing guard strikes when moving fast against the corridor', () {
    final s = TrackSnapper(c);
    // warm-up + lock-in: two fixes 100 ms apart at the same spot (too close
    // in time to record a movement bearing — dt must exceed 0.2 s)
    s.process(fixAt(c, 59990, ts: 300, speedMs: 11.1, alongM: -10));
    s.process(fixAt(c, 59990, ts: 400, speedMs: 11.1, alongM: -10));
    // train keeps moving north while GPS says north -> no strike
    final r2 = s.process(fixAt(c, 60000, ts: 2000, speedMs: 11.1, alongM: 5, lateralM: 10));
    // movement bearing = north = corridor bearing -> no strike
    expect(r2.info, isNot('bearing_guard'));
    // now move the fix southwards while speed is still positive
    final r3 = s.process(fixAt(c, 59990, ts: 3000, speedMs: 11.1, alongM: -15, lateralM: 10));
    expect(r3.info, 'bearing_guard');
    expect(r3.pkM, closeTo(60005, 1e-6));
  });

  test('dead reckoning: ESTIMATED within 120 s then NO_FIX', () {
    final s = TrackSnapper(c);
    // warm-up + lock-in with speed 20 m/s
    s.process(fixAt(c, 50000, ts: 500, speedMs: 20));
    s.process(fixAt(c, 50000, ts: 800, speedMs: 20));
    final r60 = s.tick(800 + 60000);
    expect(r60.status, TrackStatus.estimated);
    expect(r60.pkM, greaterThan(50000));
    final r130 = s.tick(800 + 130000);
    expect(r130.status, TrackStatus.noFix);
  });

  test('direction detection eastbound after movement', () {
    final s = TrackSnapper(c);
    var last = s.process(fixAt(c, 50000, ts: 1000, speedMs: 16));
    for (var i = 1; i <= 6; i++) {
      last = s.process(fixAt(c, 50000 + i * 50, ts: 1000 + i * 1000, speedMs: 16));
    }
    expect(last.direction, TrainDirection.eastbound);
    expect(last.nextStation, isNull);
  });

  test('nextStationAfter works on real-style station list', () {
    final withStations = CorridorData.build(
      coords: c.coords,
      cum: c.cumDistM,
      stations: const [
        Station(name: 'A', nameAr: '', nameFr: '', lat: 36.41, lon: 4.6, pkM: 11000, osmId: 1),
        Station(name: 'B', nameAr: '', nameFr: '', lat: 36.46, lon: 4.6, pkM: 66000, osmId: 2),
      ],
      generatedAtUtc: 'test',
      source: 'synthetic',
    );
    final s = TrackSnapper(withStations);
    // warm-up + lock-in at PK 30000 (2 consecutive fixes)
    s.process(fixAt(withStations, 30000, ts: 1000));
    final r = s.process(fixAt(withStations, 30000, ts: 2000));
    expect(r.nextStation?.name, 'B');
    expect(r.distanceToNextKm, closeTo(36.0, 0.2));
  });
}
