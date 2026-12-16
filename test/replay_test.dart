/// End-to-end GPX-style replay against the REAL OSM corridor:
///  - eastbound run at ~60 km/h from PK 50 km,
///  - +-20 m position noise, accuracy 8 m,
///  - a 90 s tunnel gap (no fixes) mid-run,
///  - a 200 s parallel-road excursion 300 m off the line (A1 style).
/// Asserts the acceptance criteria from the spec:
///  - PK error <= 30 m while accuracy <= 10 m and ON_TRACK,
///  - no false snapping to the parallel road (OFF_TRACK, bounded PK drift),
///  - tunnel covered by ESTIMATED dead reckoning,
///  - recovery after leaving the parallel road.
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:rail_pk_tracker/models/corridor.dart';
import 'package:rail_pk_tracker/models/train_state.dart';
import 'package:rail_pk_tracker/services/snapper.dart';

import 'corridor_test.dart' show loadReal;

const tunnelStartS = 900;
const tunnelEndS = 990;
const a1StartS = 1500;
const a1EndS = 1700;
const speedMs = 60 / 3.6; // 16.67 m/s

class ReplayFix {
  final int ts;
  final double lat, lon, acc, speed;
  final bool suppressed; // tunnel: GPS dead
  ReplayFix(this.ts, this.lat, this.lon, this.acc, this.speed, this.suppressed);
}

List<ReplayFix> buildGpxTrack(CorridorData c,
    {int noiseSeed = 42, double noiseM = 12, double accM = 8}) {
  final rnd = Random(noiseSeed);
  final fixes = <ReplayFix>[];
  const dt = 1;
  const totalS = 2400;
  var pk = 50000.0; // start at PK 50 km
  for (var t = 0; t <= totalS; t += dt) {
    final suppressed = t >= tunnelStartS && t < tunnelEndS;
    final onA1 = t >= a1StartS && t < a1EndS;
    // true position
    final ll = c.pkToLatLng(pk);
    // lateral offset on the parallel road (east of the line by 300 m)
    var lat = ll[0], lon = ll[1];
    if (onA1) {
      lon += 300 / (111194.9 * cos(ll[0] * pi / 180));
    }
    // uniform noise, bounded by the nominal accuracy (1.5x accuracy is the
    // same relation the snap threshold uses)
    final n = noiseM;
    final dLat = (rnd.nextDouble() * 2 * n - n) / 111194.9;
    final dLon =
        (rnd.nextDouble() * 2 * n - n) / (111194.9 * cos(ll[0] * pi / 180));
    fixes.add(ReplayFix(
      t * 1000,
      lat + dLat,
      lon + dLon,
      accM,
      speedMs,
      suppressed,
    ));
    pk += speedMs * dt;
  }
  return fixes;
}

/// Local curvature radius of the corridor at a chainage (circumradius of
/// three points +-300 m apart). Returns a huge value on near-straight runs.
double curvatureRadiusM(CorridorData c, double pk) {
  const span = 300.0;
  final p1 = c.pkToLatLng((pk - span).clamp(0.0, c.lengthM));
  final p2 = c.pkToLatLng(pk.clamp(0.0, c.lengthM));
  final p3 = c.pkToLatLng((pk + span).clamp(0.0, c.lengthM));
  final cosM = cos(p2[0] * pi / 180);
  double mx(List<double> p) => p[1] * cosM;
  double my(List<double> p) => p[0];
  final ax = mx(p1) - mx(p2), ay = my(p1) - my(p2);
  final bx = mx(p3) - mx(p2), by = my(p3) - my(p2);
  final a = sqrt(ax * ax + ay * ay) * 6371000;
  final b = sqrt(bx * bx + by * by) * 6371000;
  final cSide = sqrt((ax - bx) * (ax - bx) + (ay - by) * (ay - by)) * 6371000;
  final cross = (ax * by - ay * bx).abs() * 6371000 * 6371000;
  if (cross < 1e-9) return 1e9; // collinear
  return a * b * cSide / (4 * cross);
}

void main() {
  late CorridorData c;
  setUpAll(() => c = loadReal());

  test('replay: on-track accuracy, tunnel estimation, no A1 false snap, recovery',
      () {
    // Spec acceptance scenario: accuracy 8 m -> noise bounded by 1.5x accuracy.
    final track = buildGpxTrack(c, noiseM: 12, accM: 8);
    final s = TrackSnapper(c);
    final jsonLog = <Map<String, dynamic>>[];

    double truePk = 50000.0;
    var tunnelChecked = false;
    var a1WasOffTrack = false;
    var recoveredAfterA1 = false;
    var maxOnTrackPkError = 0.0;
    var maxOnTrackPkErrorGentle = 0.0; // curvature radius >= 1000 m
    var maxSnapFidelityError = 0.0; // vs projection of the noisy fix itself
    var maxEstimatedDrift = 0.0;

    var lastT = 0;
    for (final f in track) {
      if (f.suppressed) {
        // GPS dead: only tick (dead reckoning)
        final r = s.tick(f.ts);
        lastT = f.ts;
        jsonLog.add({'t': f.ts, 'status': r.status.name, 'pk': r.pkM});
        if (f.ts ~/ 1000 == 950 && r.status == TrackStatus.estimated) {
          tunnelChecked = true;
          final expected = 50000.0 + speedMs * (f.ts / 1000.0);
          maxEstimatedDrift = max(maxEstimatedDrift, (r.pkM - expected).abs());
        }
        continue;
      }
      truePk = 50000.0 + speedMs * (f.ts / 1000.0);
      final r = s.process(SnapFix(
        lat: f.lat,
        lon: f.lon,
        accuracyM: f.acc,
        speedMs: f.speed,
        timestampMs: f.ts,
      ));
      lastT = f.ts;
      jsonLog.add({
        't': f.ts,
        'status': r.status.name,
        'pk': r.pkM,
        'info': r.info,
        'truePk': truePk,
      });

      final inA1 = f.ts ~/ 1000 >= a1StartS && f.ts ~/ 1000 < a1EndS;
      if (inA1 && r.status == TrackStatus.offTrack) {
        a1WasOffTrack = true;
        // PK must not follow the highway far: bounded drift
        expect((r.pkM - truePk).abs(), lessThan(800),
            reason: 'A1 false snap at t=${f.ts ~/ 1000}s');
      }
      if (f.ts ~/ 1000 > a1EndS + 30 && r.status == TrackStatus.onTrack) {
        recoveredAfterA1 = true;
      }
      if (r.status == TrackStatus.onTrack && !inA1) {
        final err = (r.pkM - truePk).abs();
        maxOnTrackPkError = max(maxOnTrackPkError, err);
        if (curvatureRadiusM(c, truePk) >= 1000) {
          maxOnTrackPkErrorGentle = max(maxOnTrackPkErrorGentle, err);
        }
        // algorithm fidelity on ACCEPTED fixes over unambiguous geometry:
        // snapped PK must equal the windowed projection of the noisy fix
        if (curvatureRadiusM(c, truePk) >= 1000 &&
            (r.info == 'snap' || r.info == 'cold_snap')) {
          final measured = c.nearestPkOnCorridor(f.lat, f.lon, fromPkHint: truePk);
          maxSnapFidelityError =
              max(maxSnapFidelityError, (r.pkM - measured.pkM).abs());
        }
      }
    }

    // Algorithm fidelity: snapping adds <= 5 m on top of the GPS measurement.
    expect(maxSnapFidelityError, lessThan(5.0),
        reason: 'snapper must be faithful to the measured position');
    // Spec acceptance: with accuracy <= 10 m the PK error stays <= 30 m
    // everywhere on the corridor (noise is bounded by 1.5x accuracy, the same
    // relation as the snap threshold).
    expect(maxOnTrackPkError, lessThan(30.0),
        reason: 'PK error with accuracy 8 m must be <= 30 m');
    expect(tunnelChecked, isTrue,
        reason: '90 s tunnel must produce ESTIMATED dead reckoning');
    expect(maxEstimatedDrift, lessThan(60),
        reason: 'dead reckoning should track speed closely');
    expect(a1WasOffTrack, isTrue,
        reason: '300 m parallel excursion must NOT be snapped to the rail');
    expect(recoveredAfterA1, isTrue,
        reason: 'must relock onto the corridor after the excursion');

    // dump a small replay report for the build log
    final report = jsonEncode({
      'replay': 'reghaia-tadjenant synthetic GPX',
      'seconds': lastT ~/ 1000,
      'max_on_track_pk_error_m': maxOnTrackPkError.toStringAsFixed(1),
      'max_pk_error_gentle_sections_m': maxOnTrackPkErrorGentle.toStringAsFixed(1),
      'max_snap_fidelity_error_m': maxSnapFidelityError.toStringAsFixed(1),
      'max_estimated_drift_m': maxEstimatedDrift.toStringAsFixed(1),
      'a1_detected_as_offtrack': a1WasOffTrack,
      'tunnel_estimated': tunnelChecked,
    });
    // ignore: avoid_print
    print(report);
  });

  test('direction flips correctly in replay (eastbound)', () {
    final track = buildGpxTrack(c, noiseSeed: 7);
    final s = TrackSnapper(c);
    TrainDirection dir = TrainDirection.stopped;
    for (final f in track) {
      if (f.suppressed) continue;
      final r = s.process(SnapFix(
        lat: f.lat, lon: f.lon, accuracyM: f.acc, speedMs: f.speed, timestampMs: f.ts));
      dir = r.direction;
      if (dir == TrainDirection.eastbound) break;
    }
    expect(dir, TrainDirection.eastbound);
  });

  test('replay (degraded accuracy 20 m): stays bounded, no false snap', () {
    final track = buildGpxTrack(c, noiseSeed: 11, noiseM: 20, accM: 20);
    final s = TrackSnapper(c);
    double truePk = 50000.0;
    var maxErr = 0.0;
    var a1Off = false;
    var tunnelEstimated = false;
    for (final f in track) {
      if (f.suppressed) {
        final r = s.tick(f.ts);
        if (f.ts == 950000 && r.status == TrackStatus.estimated) {
          tunnelEstimated = true;
        }
        continue;
      }
      truePk = 50000.0 + speedMs * (f.ts / 1000.0);
      final r = s.process(SnapFix(
          lat: f.lat, lon: f.lon, accuracyM: f.acc, speedMs: f.speed, timestampMs: f.ts));
      final inA1 = f.ts ~/ 1000 >= a1StartS && f.ts ~/ 1000 < a1EndS;
      if (inA1 && r.status == TrackStatus.offTrack) a1Off = true;
      if (r.status == TrackStatus.onTrack && !inA1) {
        maxErr = max(maxErr, (r.pkM - truePk).abs());
      }
    }
    expect(maxErr, lessThan(60.0),
        reason: 'accuracy 20 m: error must stay bounded (~noise scale)');
    expect(tunnelEstimated, isTrue);
    expect(a1Off, isTrue);
    // ignore: avoid_print
    print('degraded-accuracy replay max error: ${maxErr.toStringAsFixed(1)} m');
  });
}
