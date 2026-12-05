/// The snapping / PK engine. PURE Dart (no Flutter imports) so it can be unit
/// tested directly. Implements the spec:
///   - search window +-2000 m around the last chainage;
///   - adaptive snap threshold: max(35 m, 1.5 x accuracy), capped at 80 m;
///   - fixes with accuracy > 50 m are rejected as LOW_ACCURACY;
///   - 3 consecutive out-of-threshold fixes -> OFF_TRACK (hysteresis);
///   - anti-jump: reject a PK change larger than speed*dt + 150 m;
///   - bearing guard: while moving faster than 5 km/h, a fix whose movement
///     bearing contradicts the corridor bearing (>100 deg) earns a strike
///     (protects the A1 parallel-road stretch against false snaps);
///   - dead reckoning: up to 120 s of lost fixes are extrapolated along the
///     line and flagged ESTIMATED; beyond that -> NO_FIX.
library;

import '../models/corridor.dart';
import '../models/train_state.dart';
import 'geo_utils.dart';

class SnapFix {
  final double lat;
  final double lon;
  final double accuracyM;
  final double speedMs; // >= 0, <= 0 when unknown
  final int timestampMs;
  const SnapFix({
    required this.lat,
    required this.lon,
    required this.accuracyM,
    required this.speedMs,
    required this.timestampMs,
  });
}

class SnapperConfig {
  final double baseThresholdM;
  final double adaptiveMaxM;
  final double lowAccuracyM;
  final double windowM;
  final int offTrackStrikes;
  final int deadReckonMaxS;
  /// Seconds without a fix before the ESTIMATED (dead-reckoning) state kicks
  /// in. Must exceed the expected fix cadence: with a 20 s update interval
  /// set it to ~30 s so normal inter-fix ticks stay ON_TRACK.
  final double deadReckonKickInS;
  final double antiJumpBufferM;
  final double minBearingSpeedMs;
  final double bearingGuardDeg;
  final int directionWindowSamples;
  final double directionMinDeltaM;
  final double stopSpeedMs;
  /// Consecutive in-threshold fixes required before the FIRST snap is
  /// accepted. Never trust a single first fix (best practice quoted from
  /// live_train_tracking's FixFilter `reanchorAfter = 3` and OpenTracks'
  /// accuracy gate): with ~1 Hz fixes the lock-in costs ~2 s.
  final int coldLockFixes;

  const SnapperConfig({
    this.baseThresholdM = 35,
    this.adaptiveMaxM = 80,
    this.lowAccuracyM = 50,
    this.windowM = 2000,
    this.offTrackStrikes = 3,
    this.deadReckonMaxS = 120,
    this.deadReckonKickInS = 2.0,
    this.antiJumpBufferM = 150,
    this.minBearingSpeedMs = 5 / 3.6,
    this.bearingGuardDeg = 100,
    this.directionWindowSamples = 5,
    this.directionMinDeltaM = 25,
    this.stopSpeedMs = 0.6,
    this.coldLockFixes = 2,
  });
}

class SnapResult {
  final TrackStatus status;
  final double pkM; // last accepted PK (or dead-reckoned PK when estimated)
  final double offsetM;
  final bool estimated;
  final String info; // machine-readable reason for the last decision
  final TrainDirection direction;
  final Station? nextStation;
  final double distanceToNextKm;
  final double lastRawLat;
  final double lastRawLon;
  final double lastAccuracyM;
  final int timestampMs;
  /// Smoothed movement heading in degrees clockwise from north (circular
  /// mean of the last movement bearings = course over ground), kept while
  /// stationary; null until the first real movement sample.
  final double? headingDeg;

  const SnapResult({
    required this.status,
    required this.pkM,
    required this.offsetM,
    required this.estimated,
    required this.info,
    required this.direction,
    required this.nextStation,
    required this.distanceToNextKm,
    required this.lastRawLat,
    required this.lastRawLon,
    required this.lastAccuracyM,
    required this.timestampMs,
    this.headingDeg,
  });
}

class _Trail {
  double pk;
  final int ts;
  _Trail(this.pk, this.ts);
}

class TrackSnapper {
  final CorridorData corridor;
  final SnapperConfig config;

  TrackSnapper(this.corridor, {SnapperConfig? cfg})
      : config = cfg ?? const SnapperConfig(),
        assert(corridor.isReady);

  double? _lastPk;
  double? _lastOffset;
  double? _prevRawPk; // raw projection of the previous fix (anti-jump baseline)
  int _consecCold = 0; // consecutive good fixes toward the cold-start lock
  int _strikes = 0;
  int _lastFixTs = 0;
  double _lastSpeedMs = 0;
  TrackStatus _status = TrackStatus.noFix;
  bool _estimated = false;
  String _info = 'init';
  final List<_Trail> _trail = [];
  final List<double> _recentMoveBearings = [];
  double? _lastHeadingDeg;

  /// Compass-smooth heading (course over ground): circular mean of the last
  /// movement bearings. Kept while the train is stationary so the marker
  /// keeps its orientation; null until the first real movement sample.
  double? get smoothedHeadingDeg {
    if (_recentMoveBearings.isEmpty) return _lastHeadingDeg;
    final deg = meanBearingDeg(_recentMoveBearings);
    if (deg != null) _lastHeadingDeg = deg;
    return _lastHeadingDeg;
  }

  SnapResult get last => _result(TrackStatus.noFix);

  /// Feed one GPS fix through the engine.
  SnapResult process(SnapFix fix) {
    // 1) accuracy gate
    if (fix.accuracyM > config.lowAccuracyM) {
      _info = 'low_accuracy';
      return _result(TrackStatus.lowAccuracy, fix: fix);
    }

    final dtS = _lastFixTs <= 0 ? 0.0 : (fix.timestampMs - _lastFixTs) / 1000.0;
    final speed = fix.speedMs >= 0 ? fix.speedMs : 0.0;

    // movement bearing of this fix vs previous raw position; keep the last 3
    // so the marker (and the guard) use a SMOOTHED heading (per-fix bearings
    // are dominated by GPS noise when the per-step motion is ~ the noise
    // amplitude). A bearing sample needs either a positive GPS speed OR a
    // real displacement (>= 4 m) — covers receivers that report speed < 0.
    if (_lastRaw != null && dtS > 0.2) {
      final movedM =
          haversineM(_lastRaw![0], _lastRaw![1], fix.lat, fix.lon);
      if (speed > 0.2 || movedM >= 4.0) {
        _recentMoveBearings
            .add(bearingDeg(_lastRaw![0], _lastRaw![1], fix.lat, fix.lon));
        while (_recentMoveBearings.length > 3) {
          _recentMoveBearings.removeAt(0);
        }
      }
    }

    // 2) candidate snap (windowed around the last trusted chainage)
    final hint = _lastPk ?? _prevRawPk;
    final hit = corridor.nearestPkOnCorridor(fix.lat, fix.lon, fromPkHint: hint);
    final prevRawPk = _prevRawPk;

    final threshold = (config.baseThresholdM > 1.5 * fix.accuracyM
            ? config.baseThresholdM
            : 1.5 * fix.accuracyM)
        .clamp(0.0, config.adaptiveMaxM);

    if (_lastPk == null) {
      // cold start: lock-in needs N consecutive in-threshold fixes
      // (warm-up). Never trust a single first fix — even a fresh one can be
      // a noisy outlier. The adaptive threshold already accounts for the
      // fix accuracy (max(35 m, 1.5 x accuracy)) and the controller's age
      // gate killed any cached fix, so two consecutive in-threshold fixes
      // are solid evidence of a real position. The raw position is always
      // recorded so the UI marker is visible from the very first fix.
      if (hit.offsetM > config.windowM) {
        // The first fix is kilometres off the line: no grace period, no fake
        // PK flash — immediately OFF_TRACK anchored on the nearest chainage.
        _consecCold = 0;
        _status = TrackStatus.offTrack;
        _info = 'cold_far';
        _followIfOffTrack(hit, fix, speed);
      } else if (hit.offsetM <= threshold) {
        _consecCold++;
        if (_consecCold >= config.coldLockFixes) {
          _accept(hit, fix, speed);
          _status = TrackStatus.onTrack;
          _info = 'cold_snap';
        } else {
          // warming up: stay NO_FIX (the UI draws the raw "you are here"
          // marker) and record the raw position.
          _status = TrackStatus.noFix;
          _info = 'warmup';
          _lastRaw = [fix.lat, fix.lon];
        }
      } else {
        _consecCold = 0;
        _strikes++;
        _info = 'cold_miss';
        if (_strikes >= config.offTrackStrikes) {
          _status = TrackStatus.offTrack;
          _followIfOffTrack(hit, fix, speed);
        }
      }
      _prevRawPk = hit.pkM;
      return _result(_status, fix: fix, offsetOverride: hit.offsetM);
    }

    // 3) anti-jump: a PK change faster than physically possible is rejected.
    // Baseline is the previous fix's RAW projection, so smooth geometry shifts
    // on curves never false-trigger; only genuine discontinuities do.
    final maxAdvance = speed * dtS + config.antiJumpBufferM;
    final dpk = (hit.pkM - (prevRawPk ?? _lastPk!)).abs();
    if (prevRawPk != null && dpk > maxAdvance) {
      _strikes++;
      _info = 'anti_jump';
      if (_strikes >= config.offTrackStrikes) {
        _status = TrackStatus.offTrack;
      }
      _followIfOffTrack(hit, fix, speed);
      _prevRawPk = hit.pkM;
      return _result(_status, fix: fix, offsetOverride: hit.offsetM);
    }
    // (follow happens on every fix while OFF_TRACK — see _followIfOffTrack)

    // 4) bearing guard: sustained movement that contradicts the corridor
    // heading while still close to the line (anti-parallel road protection).
    final corridorBearing = hit.segmentBearingDeg;
    final meanMove = meanBearingDeg(_recentMoveBearings);
    if (meanMove != null &&
        _recentMoveBearings.length >= 2 &&
        speed > config.minBearingSpeedMs &&
        bearingDiffDeg(meanMove, corridorBearing) > config.bearingGuardDeg &&
        hit.offsetM <= config.adaptiveMaxM * 2) {
      _strikes++;
      _info = 'bearing_guard';
      if (_strikes >= config.offTrackStrikes) {
        _status = TrackStatus.offTrack;
      }
      _followIfOffTrack(hit, fix, speed);
      _prevRawPk = hit.pkM;
      return _result(_status, fix: fix, offsetOverride: hit.offsetM);
    }

    // 5) threshold check with hysteresis
    if (hit.offsetM <= threshold) {
      _accept(hit, fix, speed);
      _status = TrackStatus.onTrack;
      _estimated = false;
      _info = 'snap';
    } else {
      _strikes++;
      _info = 'out_of_threshold';
      if (_strikes >= config.offTrackStrikes) {
        _status = TrackStatus.offTrack;
      }
      // While OFF_TRACK the displayed chainage follows the raw projection on
      // EVERY fix (not only on the 3rd strike) so the HUD "nearest point"
      // keeps moving with the vehicle.
      _followIfOffTrack(hit, fix, speed);
    }
    _prevRawPk = hit.pkM;
    return _result(_status, fix: fix);
  }

  /// While OFF_TRACK the displayed chainage follows the raw projection so the
  /// UI/PK keeps moving with the vehicle (flagged untrusted) instead of
  /// freezing and tripping anti-jump forever.
  void _followIfOffTrack(CorridorHit hit, SnapFix fix, double speed) {
    if (_status != TrackStatus.offTrack) return;
    _lastPk = hit.pkM;
    _lastOffset = hit.offsetM;
    _lastFixTs = fix.timestampMs;
    _lastSpeedMs = speed;
    _lastRaw = [fix.lat, fix.lon];
    _drPk = null;
  }

  /// Called once per second (also when fixes stop arriving, e.g. in a tunnel)
  /// to run the dead reckoning timer and advance the estimated chainage.
  SnapResult tick(int nowMs) {
    if (_lastPk == null) return _result(TrackStatus.noFix);
    final sinceFixS = (nowMs - _lastFixTs) / 1000.0;
    if (_status == TrackStatus.onTrack || _status == TrackStatus.stopped) {
      if (sinceFixS > config.deadReckonKickInS) {
        if (sinceFixS <= config.deadReckonMaxS && _lastSpeedMs > 0.3) {
          _status = TrackStatus.estimated;
          _estimated = true;
          _info = 'dead_reckoning';
          _drPk = _lastPk! + _lastSpeedMs * sinceFixS;
        } else if (sinceFixS > config.deadReckonMaxS) {
          _status = TrackStatus.noFix;
          _info = 'fix_lost';
        }
      }
    } else if (_status == TrackStatus.estimated) {
      if (sinceFixS <= config.deadReckonMaxS && _lastSpeedMs > 0.3) {
        _drPk = _lastPk! + _lastSpeedMs * sinceFixS;
      }
      if (sinceFixS > config.deadReckonMaxS) {
        _status = TrackStatus.noFix;
        _estimated = false;
        _drPk = null;
        _info = 'fix_lost';
      }
    } else if (_status == TrackStatus.offTrack) {
      // Fixes stopped arriving while off-track (GPS lost): degrade to NO_FIX
      // after the same staleness window as the on-track path so the UI does
      // not show a frozen position forever.
      if (sinceFixS > config.deadReckonMaxS) {
        _status = TrackStatus.noFix;
        _info = 'fix_lost';
      }
    }
    return _result(_status);
  }

  void _accept(CorridorHit hit, SnapFix fix, double speed) {
    _lastPk = hit.pkM;
    _lastOffset = hit.offsetM;
    _strikes = 0;
    _lastFixTs = fix.timestampMs;
    _lastSpeedMs = speed;
    _lastRaw = [fix.lat, fix.lon];
    _drPk = null;
    _trail.add(_Trail(hit.pkM, fix.timestampMs));
    _trimTrail();
  }

  void _trimTrail() {
    while (_trail.length > config.directionWindowSamples) {
      _trail.removeAt(0);
    }
    if (_trail.length >= 2) {
      final dpk = _trail.last.pk - _trail.first.pk;
      if (_trail.last.ts - _trail.first.ts >= 2000 &&
          dpk.abs() >= config.directionMinDeltaM &&
          _lastSpeedMs > config.stopSpeedMs) {
        _direction = dpk > 0 ? TrainDirection.eastbound : TrainDirection.westbound;
      } else if (_lastSpeedMs <= config.stopSpeedMs) {
        _direction = TrainDirection.stopped;
      }
    }
  }

  TrainDirection _direction = TrainDirection.stopped;
  List<double>? _lastRaw;
  double? _drPk;

  SnapResult _result(TrackStatus status,
      {SnapFix? fix, double? offsetOverride}) {
    final pk = (_estimated && _drPk != null)
        ? _drPk!.clamp(0.0, corridor.lengthM).toDouble()
        : (_lastPk ?? 0.0);
    final st = corridor.nextStationAfter(pk);
    final raw = fix != null ? [fix.lat, fix.lon] : (_lastRaw ?? const [0.0, 0.0]);
    return SnapResult(
      status: status,
      pkM: pk,
      offsetM: offsetOverride ?? _lastOffset ?? 0,
      estimated: _estimated,
      info: _info,
      direction: _direction,
      headingDeg: smoothedHeadingDeg,
      nextStation: st,
      distanceToNextKm: st == null ? 0 : ((st.pkM - pk) / 1000).clamp(0.0, 9999.0),
      lastRawLat: raw[0],
      lastRawLon: raw[1],
      lastAccuracyM: fix?.accuracyM ?? 0,
      timestampMs: fix?.timestampMs ?? _lastFixTs,
    );
  }
}
