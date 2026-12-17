/// Tracking engine that runs IN THE MAIN ISOLATE (no background-service
/// plugin, no separate Flutter engine, no watchdog receiver).
///
/// WHY THIS ARCHITECTURE (crash fix): the previous pipelines crashed the
/// process natively when tracking started — first via
/// flutter_background_service (second engine + watchdog crash loop), then via
/// geolocator's `foregroundNotificationConfig`, whose unguarded Java
/// notification/startForeground path runs on the main thread: any exception
/// there kills the whole app and Dart guards cannot prevent it.
///
/// Screen-off continuity is now provided by OUR OWN minimal location
/// foreground service (`TrackingService.kt`), where every step is wrapped in
/// try/catch and failures are written to the diagnostics log instead of
/// crashing. The position stream itself uses the plain Android LocationManager
/// (forceLocationManager, no Google Play Services dependency). Every Dart
/// step is also fully guarded: `start()` returns an error string instead of
/// ever throwing, and one bad fix/tick/broadcast can only degrade that step.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/corridor.dart';
import '../models/payload.dart';
import '../services/outbox_queue.dart';
import '../services/settings_service.dart';
import '../services/snapper.dart';
import '../services/sync/rtdb_client.dart';
import '../services/sync/session_sync_service.dart';
import '../services/tracking_service_control.dart';
import 'geo_utils.dart';

class TrackingController {
  TrackingController() {
    unawaited(_initPersistedIdentity());
  }

  bool _storesReady = false;

  /// MAX-RATE GPS (user request: "اجعل gps يعمل دائما ويتحدث لأقصى حد
  /// مسموح"). The position stream runs at the provider's native cadence
  /// (~1 Hz with QUALITY_HIGH_ACCURACY + distanceFilter 0 — the same config
  /// OpenTracks and the live_train_tracking demo use; Android cannot deliver
  /// faster than the GPS hardware). Only the FIREBASE broadcast stays on the
  /// slower, user-configurable cadence (settings.broadcastIntervalSec).
  ///
  /// Anti-ghost gate: Android's LocationManager delivers the last-known
  /// CACHED location as the very first stream callback and geolocator's
  /// isBetterLocation() always accepts a first fix (no baseline yet). That
  /// stale cached fix — possibly hours old and kilometres away — is what
  /// flashed the fake "PK 1" signal before vanishing. Anything older than
  /// [maxFixAgeMs] never reaches the snapper.
  ///
  /// Clock-skew compensation (v1.3.5 → rewritten in v1.3.9): field logs
  /// showed devices whose clocks ran BEHIND GPS time (2026-12-08: ~2.15 s;
  /// 2026-12-15, dev-mxc25i10: ~6.8 s), so every fresh fix arrived with a
  /// NEGATIVE age and the fixed "-2000 ms future margin" rejected ALL of
  /// them (fixes=0, pk=0, nothing on the map — the app hangs on
  /// "acquiring GPS"). The offset is LEARNED from the stream (median of
  /// the last 8 raw offsets) and every fix timestamp is normalised into
  /// the device clock domain BEFORE any age logic (fixTs = rawTs − skew).
  ///
  /// v1.3.5 had two bugs, both fatal on skewed devices:
  ///   1. INVERTED SIGN — it computed fixTs = rawTs + skew, pushing an
  ///      already-future GPS timestamp FURTHER into the future (field log:
  ///      compensated age −13670 ms while the real lag was only ~6.8 s —
  ///      exactly double). Nothing was ever accepted.
  ///   2. MAX-FOREVER LEARNING — the skew kept the most-future timestamp
  ///      ever seen, so one wild outlier permanently poisoned it.
  ///
  /// v1.3.9 adds a RECOVERY GATE: when fixes keep arriving but none was
  /// accepted for 45 s (5 consecutive rejections), the next sane fix is
  /// accepted anyway and the skew is resynced from it — GPS acquisition
  /// can never wedge forever again, whatever a future device throws at
  /// us. Fresh fixes still pass with age ≈ 0 and genuine cached replays
  /// stay stale-positive and rejected. Also keeps the snapper's
  /// dead-reckoning clock honest: tick() compares fix timestamps with the
  /// device clock, so without normalisation the skew silently inflated
  /// the "time since last fix" and triggered spurious ESTIMATED states.
  static const maxFixAgeMs = 8000;

  /// Learned device-vs-GPS clock offset (ms). Positive = the device clock
  /// lags GPS time by this much (GPS timestamps arrive dated into the
  /// device's future). v1.3.9: estimated as the MEDIAN of the most recent
  /// raw offsets — the old most-future-forever rule let a single outlier
  /// poison the estimate permanently. Reset on stop/start (re-learned
  /// within one fix).
  int _clockSkewMs = 0;
  int _lastSkewLogMs = 0;

  /// v1.3.9 skew learning: rolling window of recent future-offset samples
  /// (ms) + staleness-gate state feeding the recovery path.
  static const _offSampleWindow = 8;
  final List<int> _offSamples = <int>[];
  int _dropStreak = 0;

  /// Device-clock time of the last ACCEPTED fix (0 = none yet this
  /// session). Together with [_startedAtMs] it drives the recovery gate.
  int _lastAcceptedFixAtMs = 0;

  /// Device-clock time tracking started this session.
  int _startedAtMs = 0;

  CorridorData? corridor;
  TrackSnapper? snapper;
  OutboxQueue? outbox;
  SessionSyncService? sync;
  Timer? _tickTimer;
  Timer? _broadcastTimer;
  StreamSubscription<Position>? _fixSub;
  StreamController<Map<String, dynamic>>? _stateCtrl;
  SnapResult? _last;
  int _seq = 0;
  String _deviceId = '';
  AppSettings _settings = const AppSettings();
  SettingsService? _settingsSvc;
  bool _running = false;
  bool _fgsStarted = false;

  /// Optional state hook (the arrival-alarm service subscribes through the
  /// provider so the alarm evaluates every pushed state). The hook is
  /// invoked OUTSIDE the controller's try block below at the caller's own
  /// guard — never allowed to break tracking.
  void Function(Map<String, dynamic> state)? onStateUpdate;

  /// v1.4.5: additional state hooks (the track recorder subscribes here so a
  /// trip is recorded even with the screen off — the engine keeps pushing
  /// state from geolocator's foreground service while the UI is not visible).
  final List<void Function(Map<String, dynamic> state)> _stateHooks = [];

  void addStateHook(void Function(Map<String, dynamic> state) hook) {
    if (!_stateHooks.contains(hook)) _stateHooks.add(hook);
  }

  void removeStateHook(void Function(Map<String, dynamic> state) hook) {
    _stateHooks.remove(hook);
  }

  double _lastSpeedKmh = 0;
  (List<double>, int)? _prevRaw;

  // --- GPS health / auto-recovery (v1.3.3) ---
  // Field log 2026-12-06 showed: "fix stream error: The location service on
  // the device is disabled." -> the stream died and the user had to press
  // stop/start manually. We now (a) watch the system location-service status
  // and resume the stream the moment it is re-enabled, (b) run a watchdog
  // that re-subscribes when the stream went silent or errored, and (c) emit
  // a 60 s "gps health" line so "tracking not working" is diagnosable from
  // the diagnostics log alone.
  StreamSubscription<ServiceStatus>? _svcStatusSub;
  Timer? _healthTimer;
  bool _fixStreamBroken = false;
  int _lastFixAtMs = 0;
  double _lastFixAccM = 0;
  int _fixCount = 0;
  int _lastResubscribeAtMs = 0;

  bool get isRunning => _running;
  String get deviceId => _deviceId;

  /// Live snap state for the UI (same payload shape as before).
  Stream<Map<String, dynamic>> state() {
    _stateCtrl?.close();
    final ctrl = StreamController<Map<String, dynamic>>.broadcast();
    _stateCtrl = ctrl;
    if (_last != null) {
      scheduleMicrotask(() => ctrl.add(_stateToMap(_last!)));
    }
    return ctrl.stream;
  }

  /// Loads device id + settings early so the UI can show the queue count and
  /// the pairing code even before tracking starts. Also opens Hive/outbox and
  /// creates the sync service NOW (not in start()): the pairing screen
  /// generates codes through it, and the sender's session id is restored so
  /// broadcasts survive an app restart. v1.3.1 fix — previously the pairing
  /// screen wrote a pairing doc but sync.sessionId stayed empty and NOTHING
  /// was ever broadcast to /sessions/. Never throws.
  Future<void> _initPersistedIdentity() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _deviceId = prefs.getString('device_id') ?? _newDeviceId(prefs);
      // Restore the monotonic broadcast seq so a restart never reuses
      // (device_id, seq) keys and overwrites older positions/outbox rows.
      final savedSeq = prefs.getInt('last_seq') ?? 0;
      if (savedSeq > _seq) _seq = savedSeq;
      final svc = SettingsService();
      await svc.load();
      _settingsSvc = svc;
      _settings = svc.settings;
    } catch (e) {
      debugPrint('CONTROLLER: identity init failed: $e');
    }
    try {
      if (!_storesReady) {
        await Hive.initFlutter();
        _storesReady = true;
      }
      outbox ??= await OutboxQueue.open(() => _deviceId);
    } catch (e) {
      debugPrint('CONTROLLER: outbox open failed: $e');
      outbox = null;
    }
    await ensureSyncStack();
  }

  /// Creates (if needed) the RTDB client + sync service, restores the
  /// persisted sender session id and starts the outbox flush loop.
  Future<SessionSyncService?> ensureSyncStack() async {
    if (sync != null) return sync;
    try {
      if (_settingsSvc == null) {
        final svc = SettingsService();
        await svc.load();
        _settingsSvc = svc;
        _settings = svc.settings;
      }
      final cfg = await FirebaseConfig.load();
      if (!cfg.configured) return null;
      sync = SessionSyncService(
        client: RtdbClient(cfg),
        settings: _settingsSvc!,
        outbox: outbox,
        deviceId: _deviceId,
      );
      sync!.restoreSessionFromSettings();
      sync!.startFlushLoop();
      return sync;
    } catch (e) {
      debugPrint('CONTROLLER: sync init failed: $e');
      return null;
    }
  }

  /// Called by the pairing screen: generates a code through the shared sync
  /// service (writes the pairing doc, persists code + session id, cleans up
  /// the previous pairing). [ttlHours] selects the validity — v1.3.7 offers
  /// 12 h / 24 h / 48 h / 72 h / 7 d. Returns null on success or an error
  /// reason.
  Future<String?> createPairingCode(String deviceName,
      {int ttlHours = SessionSyncService.defaultPairingTtlHours}) async {
    final s = await ensureSyncStack();
    if (s == null) return 'sync_not_configured';
    try {
      await s.createPairingCode(deviceName, ttlHours: ttlHours);
      return null;
    } on PairingException catch (e) {
      return e.reason;
    } catch (e) {
      debugPrint('CONTROLLER: createPairingCode failed: $e');
      return 'network_error';
    }
  }

  /// v1.3.7: revokes the current pairing (deletes the pairing doc + session
  /// node from the server, clears persisted pairing state, stops
  /// broadcasting). Returns null on success or an error reason. Never throws.
  Future<String?> cancelPairing() async {
    final s = await ensureSyncStack();
    if (s == null) return 'sync_not_configured';
    try {
      await s.cancelPairing();
      await TrackingServiceControl.log('pairing: revoked by user');
      return null;
    } on PairingException catch (e) {
      return e.reason;
    } catch (e) {
      debugPrint('CONTROLLER: cancelPairing failed: $e');
      return 'network_error';
    }
  }

  /// Starts tracking. Returns null on success, or an error string; it NEVER
  /// throws so a plugin/OS failure can only surface as a message, never as a
  /// crash. The UI must have granted location before calling this.
  Future<String?> start() async {
    if (_running) return null;
    try {
      // Location permission is a hard requirement: the location foreground
      // service is rejected by Android 14+ when runtime location is not
      // granted.
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.unableToDetermine) {
        final granted = await Geolocator.requestPermission();
        if (granted == LocationPermission.denied ||
            granted == LocationPermission.deniedForever) {
          await TrackingServiceControl.log('start: permission denied');
          return 'permission_denied';
        }
      } else if (perm == LocationPermission.deniedForever) {
        await TrackingServiceControl.log('start: permission denied forever');
        return 'permission_denied';
      }
      await TrackingServiceControl.log(
          'start: permission=${perm.name} device=$_deviceId');

      // Fresh skew learning every session (v1.3.9): the median window and
      // the recovery gate start clean so a stale estimate can never leak
      // across a stop/start cycle.
      _startedAtMs = DateTime.now().millisecondsSinceEpoch;
      _clockSkewMs = 0;
      _offSamples.clear();
      _dropStreak = 0;
      _lastAcceptedFixAtMs = 0;

      // Core assets (bundled): corridor + snapper.
      try {
        corridor = await CorridorData.loadFromAssets();
        snapper = TrackSnapper(
          corridor!,
          cfg: SnapperConfig(
            // With max-rate fixes (~1 Hz) the dead-reckoning (ESTIMATED)
            // state only kicks in after a real gap: 30 s without any fix.
            deadReckonKickInS: 30,
          ),
        );
      } catch (e) {
        debugPrint('CONTROLLER: corridor load failed: $e');
        await TrackingServiceControl.log('start: corridor load failed: $e');
        return 'corridor_load_failed: $e';
      }

      // Persistence + optional sync (created already in _initPersistedIdentity;
      // ensured again here as a fallback), each guarded.
      try {
        if (!_storesReady) {
          await Hive.initFlutter();
          _storesReady = true;
        }
        outbox ??= await OutboxQueue.open(() => _deviceId);
      } catch (e) {
        debugPrint('CONTROLLER: outbox open failed: $e');
        outbox = null;
      }
      await ensureSyncStack();

      // Start OUR OWN guarded location foreground service: keeps fixes
      // flowing while the screen is off. All its Java/Kotlin code is
      // try/catch'd, so a failure here degrades to foreground-only tracking
      // instead of ever crashing the app.
      try {
        _fgsStarted = await TrackingServiceControl.start();
        await TrackingServiceControl.log('start: fgs started=$_fgsStarted');
      } catch (e) {
        _fgsStarted = false;
        debugPrint('CONTROLLER: fgs start failed: $e');
        await TrackingServiceControl.log('start: fgs threw: $e');
      }

      // GPS stream (plain Android LocationManager — no Google Play Services
      // dependency, no plugin-managed foreground service). MAX UPDATE RATE:
      // bestForNavigation maps to LocationRequestCompat.QUALITY_HIGH_ACCURACY
      // and WITHOUT intervalDuration the LocationManager delivers EVERY
      // provider fix (~1 Hz) instead of throttling to 20 s. A failure here
      // is non-fatal; the snapper still runs and the UI shows NO_FIX.
      //
      // v1.4.0 TTFF acceleration: the keeper stream (running since the last
      // stop / app open) already holds the GNSS engine hot, so its
      // subscription is cancelled here and the high-rate stream takes over
      // an already-warm receiver — first fix in seconds instead of ~1 min.
      // AGPS time injection is also requested (device clock 6.8 s behind
      // GPS time on the field device — many chips lock slower without it).
      _stopKeeper();
      unawaited(TrackingServiceControl.agpsAssist());
      // v1.4.1: network-provider assist window (~2.5 min) — instant
      // approximate position on cold app starts (the keeper had no time to
      // produce one) + wakes the network-location stack, which several GNSS
      // HALs use to seed the chip with approximate position + time.
      unawaited(TrackingServiceControl.netAssistStart(durationSec: 150));
      try {
        _subscribeFixes();
        await TrackingServiceControl.log('start: stream listening');
      } catch (e) {
        debugPrint('CONTROLLER: fix stream setup failed: $e');
        await TrackingServiceControl.log('start: stream setup failed: $e');
        if (_fgsStarted) {
          await TrackingServiceControl.stop();
          _fgsStarted = false;
        }
        return 'gps_stream_failed: $e';
      }

      // Auto-recovery: if the user turns location OFF mid-trip the fix
      // stream dies with LocationServiceDisabledException (seen in the field
      // log). Resume automatically the moment the service is re-enabled —
      // without requiring stop/start from the user.
      try {
        _svcStatusSub?.cancel();
        _svcStatusSub = Geolocator.getServiceStatusStream().listen((status) {
          try {
            if (!_running) return;
            if (status == ServiceStatus.enabled) {
              if (_fixStreamBroken || _fixSub == null) {
                _subscribeFixes();
                TrackingServiceControl.log(
                    'gps: service re-enabled — stream resumed');
              }
            } else {
              _fixStreamBroken = true;
              TrackingServiceControl.log('gps: service disabled — will auto-resume');
            }
          } catch (_) {}
        }, onError: (Object e) {
          TrackingServiceControl.log('gps: service status stream error: $e');
        }, cancelOnError: false);
      } catch (e) {
        TrackingServiceControl.log('gps: service status listener failed: $e');
      }

      // One-line GPS health report every 60 s while running.
      _healthTimer?.cancel();
      _healthTimer = Timer.periodic(const Duration(seconds: 60), (_) {
        try {
          if (!_running) return;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          final ageS =
              _lastFixAtMs == 0 ? -1 : (nowMs - _lastFixAtMs) / 1000.0;
          final r = _last;
          final g = _gnss;
          TrackingServiceControl.log(
              'gps health: fixes=$_fixCount last_fix_age='
              '${ageS.toStringAsFixed(0)}s acc=${_lastFixAccM.toStringAsFixed(0)}m '
              'pk=${r == null ? "-" : r.pkM.toStringAsFixed(0)} '
              'speed=${_lastSpeedKmh.toStringAsFixed(0)}km/h '
              'skew=${_clockSkewMs}ms drop_streak=$_dropStreak '
              'sats=${g == null ? "-" : "${g["used"]}/${g["view"]}"} '
              'paired=${(sync?.sessionId.isNotEmpty ?? false)}');
        } catch (_) {}
      });

      // 1 s snapping tick — guarded so one bad tick never kills the engine.
      _tickTimer?.cancel();
      _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        try {
          final s = snapper;
          if (s == null) return;
          final r = s.tick(DateTime.now().millisecondsSinceEpoch);
          _last = r;
          _pushState(r);
        } catch (e, st) {
          debugPrint('CONTROLLER: tick failed: $e\n$st');
        }
        _maybeResubscribe();
        unawaited(_pollAcqStatus());
      });

      _running = true;
      _restartBroadcastTimer();
      await TrackingServiceControl.log('start: OK (fgs=$_fgsStarted)');
      return null;
    } catch (e, st) {
      debugPrint('CONTROLLER: start failed: $e\n$st');
      await TrackingServiceControl.log('start: failed: $e');
      await _stopInternal();
      return 'start_failed: $e';
    }
  }

  Future<void> stop() async {
    try {
      await _stopInternal();
    } catch (e) {
      debugPrint('CONTROLLER: stop failed: $e');
    }
  }

  Future<void> _stopInternal() async {
    try {
      await _fixSub?.cancel();
    } catch (_) {}
    _fixSub = null;
    if (_fgsStarted) {
      try {
        await TrackingServiceControl.stop();
      } catch (_) {}
      _fgsStarted = false;
    }
    _tickTimer?.cancel();
    _tickTimer = null;
    _broadcastTimer?.cancel();
    _broadcastTimer = null;
    _svcStatusSub?.cancel();
    _svcStatusSub = null;
    _healthTimer?.cancel();
    _healthTimer = null;
    _fixStreamBroken = false;
    _lastFixAtMs = 0;
    _lastFixAccM = 0;
    _fixCount = 0;
    _lastResubscribeAtMs = 0;
    _clockSkewMs = 0;
    _offSamples.clear();
    _dropStreak = 0;
    _lastAcceptedFixAtMs = 0;
    _startedAtMs = 0;
    _keeperLast = null;
    _keeperFixes = 0;
    // v1.4.1: acquisition telemetry cleanup + close the network assist
    // window (the native timeout also self-stops, this is the fast path).
    unawaited(TrackingServiceControl.netAssistStop());
    _netFix = null;
    _gnss = null;
    _lastAcqPollMs = 0;
    _lastFixPersistMs = 0;
    // Keep the sync stack + outbox alive after stop(): the pairing screen
    // still works and a re-start must keep broadcasting under the SAME
    // session id (watchers stay paired).
    try {
      sync?.stopFlushLoop();
    } catch (_) {}
    snapper = null;
    _last = null;
    _prevRaw = null;
    _lastSpeedKmh = 0;
    _running = false;
    // v1.4.0: keep the GNSS engine warm after a stop so the NEXT start
    // locks in seconds (field logs: every stop -> start cycle paid a
    // ~40-65 s cold lock). The keeper runs only while the app process
    // lives with tracking off; closing the app ends it.
    startKeeper();
  }

  /// Settings changed elsewhere in the app: reload + restart the broadcast
  /// cadence. Never throws.
  Future<void> notifySettingsChanged() async {
    if (!_running) return;
    try {
      await _settingsSvc?.load();
      if (_settingsSvc != null) _settings = _settingsSvc!.settings;
      _restartBroadcastTimer();
    } catch (_) {}
  }

  void _restartBroadcastTimer() {
    _broadcastTimer?.cancel();
    final intervalSec =
        _settings.broadcastIntervalSec < 5 ? 5 : _settings.broadcastIntervalSec;
    _broadcastTimer = Timer.periodic(Duration(seconds: intervalSec), (_) {
      _guardedBroadcast();
    });
  }

  Future<void> _guardedBroadcast() async {
    try {
      await _broadcast();
    } catch (e) {
      debugPrint('CONTROLLER: broadcast failed: $e');
    }
  }

  /// (Re)subscribes the GPS fix stream. Called from start() and whenever the
  /// location service comes back or the stream errored/went silent.
  void _subscribeFixes() {
    try {
      _fixSub?.cancel();
    } catch (_) {}
    _fixSub = Geolocator.getPositionStream(
      locationSettings: AndroidSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0, // no filter: every provider fix
        forceLocationManager: true,
      ),
    ).listen(_onFix, onError: (Object e) {
      debugPrint('CONTROLLER: fix stream error: $e');
      TrackingServiceControl.log('fix stream error: $e');
      final msg = e.toString().toLowerCase();
      if (msg.contains('disabled') ||
          msg.contains('unavailable') ||
          msg.contains('denied')) {
        _fixStreamBroken = true;
      }
    }, cancelOnError: false);
    _fixStreamBroken = false;
    _lastResubscribeAtMs = DateTime.now().millisecondsSinceEpoch;
  }

  /// Watchdog (called from the 1 s tick): if the fix stream errored earlier
  /// (service was off) or delivered no accepted fix for >120 s while
  /// running, re-subscribe — at most once per 120 s, and only when the
  /// system location service is actually enabled (the status listener owns
  /// the disabled case). Re-subscribing is passive: it never touches the
  /// snapper, so the PK / session / watchers are unaffected.
  Future<void> _maybeResubscribe() async {
    try {
      if (!_running) return;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (_lastResubscribeAtMs != 0 &&
          nowMs - _lastResubscribeAtMs < 120000) {
        return;
      }
      final noFixForMs = _lastFixAtMs == 0 ? -1 : nowMs - _lastFixAtMs;
      final need =
          _fixStreamBroken || (_lastFixAtMs != 0 && noFixForMs > 120000);
      if (!need) return;
      final enabled = await Geolocator.isLocationServiceEnabled();
      try {
        if (!_running || !enabled) return;
        final wasBroken = _fixStreamBroken;
        final gapS =
            noFixForMs < 0 ? null : (noFixForMs / 1000).toStringAsFixed(0);
        _subscribeFixes();
        TrackingServiceControl.log(
            'gps: stream re-subscribed (was_broken=$wasBroken, '
            'no_fix_for=${gapS == null ? "-" : "${gapS}s"})');
      } catch (_) {}
    } catch (_) {}
  }

  // --- GPS keeper (v1.4.0): keep the GNSS receiver warm while tracking is
  // OFF. Field logs 2026-12-15 (dev-mxc25i10): every stop -> start cycle
  // powered the chip down during the gap and the next start paid a ~40-65 s
  // cold lock (TTFF) — "البرنامج يعلق في اكتساب اشارة GPS". While this
  // stream runs (app open, tracking stopped), the OS keeps the GNSS engine
  // hot, and the LocationManager also delivers fast NETWORK fixes which
  // surface as an approximate position on the map until the first real GPS
  // fix arrives. Battery note: the keeper only lives while the app process
  // is alive with tracking stopped; closing the app stops it. The tracking
  // stream always replaces it on start().
  StreamSubscription<Position>? _keeperSub;
  int _keeperFixes = 0;
  Position? _keeperLast;
  int _keeperLogAtMs = 0;

  // --- v1.4.1 live acquisition telemetry ---
  // Satellite counters (from the tracking service via the method channel)
  // and the network-provider assist fix, polled every 5 s and merged into
  // the state map while nothing is accepted yet — the HUD banner shows the
  // REAL acquisition numbers instead of a bare spinner.
  Map<String, dynamic>? _netFix;
  Map<String, dynamic>? _gnss;
  int _lastAcqPollMs = 0;
  int _lastFixPersistMs = 0;

  /// Starts (or keeps) the warm-up stream. Safe to call any time: no-op
  /// while tracking runs, idempotent otherwise. Never throws.
  void startKeeper() {
    if (_running || _keeperSub != null) return;
    try {
      unawaited(TrackingServiceControl.agpsAssist());
    } catch (_) {}
    try {
      _keeperSub = Geolocator.getPositionStream(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 25,
          forceLocationManager: true,
        ),
      ).listen(_onKeeperFix, onError: (Object e) {
        debugPrint('CONTROLLER: keeper stream error: $e');
        // A permission/service failure must not loop: stop quietly. The
        // keeper is re-armed by the next stop()/screen open anyway.
        _stopKeeper();
      }, cancelOnError: true);
      TrackingServiceControl.log('gps keeper: started (chip warm-up)');
    } catch (e) {
      debugPrint('CONTROLLER: keeper start failed: $e');
      _keeperSub = null;
    }
  }

  void _stopKeeper() {
    try {
      _keeperSub?.cancel();
    } catch (_) {}
    _keeperSub = null;
  }

  void _onKeeperFix(Position p) {
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final rawTsMs = p.timestamp.millisecondsSinceEpoch;
      final rawAgeMs = nowMs - rawTsMs;
      _noteRawOffset(rawAgeMs, nowMs); // same clock -> same skew learning
      // Same anti-ghost gate as the tracking stream: no cached replays,
      // no mocked positions in the approximate-position slot either.
      final ageMs = nowMs - (rawTsMs - _clockSkewMs);
      if (ageMs < -2000 || ageMs > maxFixAgeMs || p.isMocked) return;
      _keeperFixes++;
      _keeperLast = p;
      // v1.4.1: a keeper fix is a real GNSS lock too — persist it so the
      // native AGPS helper knows the aiding data is fresh.
      unawaited(_persistFixTs(nowMs));
      if (nowMs - _keeperLogAtMs > 30000) {
        _keeperLogAtMs = nowMs;
        TrackingServiceControl.log('gps keeper: warm (fixes=$_keeperFixes '
            'acc=${p.accuracy.toStringAsFixed(0)}m)');
      }
      // Surface the approximate position on the map while tracking is off.
      if (!_running) {
        _stateCtrl?.add({
          'status': 'noFix',
          'approx_lat': p.latitude,
          'approx_lon': p.longitude,
          'approx_acc_m': p.accuracy,
          'approx_ts': nowMs,
        });
      }
    } catch (e) {
      debugPrint('CONTROLLER: keeper fix failed: $e');
    }
  }

  /// v1.4.1: polls satellite counters + the network-assist fix every 5 s
  /// (rate-limited; called from the 1 s tick) and merges them into the
  /// state map on the next tick while no accepted fix exists yet. Never
  /// throws.
  Future<void> _pollAcqStatus() async {
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs - _lastAcqPollMs < 5000) return;
      _lastAcqPollMs = nowMs;
      _gnss = await TrackingServiceControl.gnssStatus();
      _netFix = await TrackingServiceControl.netAssistStatus();
    } catch (_) {}
  }

  /// v1.4.1: persists the device time of the last fix (throttled to one
  /// write / 30 s) — the native AGPS helper reads it to decide whether the
  /// aiding data is stale (>2 h) and must be cleared before a new start.
  Future<void> _persistFixTs(int nowMs) async {
    if (nowMs - _lastFixPersistMs < 30000) return;
    _lastFixPersistMs = nowMs;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setInt('last_accepted_fix_ms', nowMs);
    } catch (_) {}
  }

  /// Records one raw (device-vs-GPS) offset sample and updates the learned
  /// skew (median of the last 8). Shared by the tracking stream and the
  /// keeper stream — both run on the same device clock.
  void _noteRawOffset(int rawAgeMs, int nowMs) {
    final futureByMs = rawAgeMs < 0 ? (-rawAgeMs).clamp(0, 60000).toInt() : 0;
    _offSamples.add(futureByMs);
    if (_offSamples.length > _offSampleWindow) _offSamples.removeAt(0);
    final learned = _medianOf(_offSamples);
    if (learned != _clockSkewMs) {
      _clockSkewMs = learned;
      if (_clockSkewMs > 1500 && nowMs - _lastSkewLogMs > 60000) {
        _lastSkewLogMs = nowMs;
        TrackingServiceControl.log('gps: clock skew detected — device '
            'clock ${_clockSkewMs}ms behind GPS time; compensating '
            '(median of ${_offSamples.length} offset samples)');
      }
    }
  }

  void _onFix(Position p) {
    try {
      // --- anti-ghost gate (fix for the "PK 1 flash then vanish" bug) ---
      // Android's LocationManager delivers the last-known CACHED location
      // as the first stream callback and geolocator always accepts a first
      // fix (isBetterLocation has no baseline yet). Reject stale cached
      // fixes and mocked positions BEFORE they reach the snapper; the UI
      // keeps showing the last good position (faded) meanwhile.
      //
      // --- clock-skew normalisation (v1.3.9, see maxFixAgeMs doc) ---
      // Median-of-samples learning of the device-vs-GPS offset, then ages
      // are compared in the DEVICE clock domain (fixTs = rawTs - skew).
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final rawTsMs = p.timestamp.millisecondsSinceEpoch;
      final rawAgeMs = nowMs - rawTsMs;
      _noteRawOffset(rawAgeMs, nowMs);
      final futureByMs =
          rawAgeMs < 0 ? (-rawAgeMs).clamp(0, 60000).toInt() : 0;
      // Recovery gate: if fixes ARE arriving but none was accepted for a
      // long stretch, the staleness gate itself is wrong on this device —
      // accept the next sane fix anyway and re-learn the offset from it,
      // so tracking can never hang on "acquiring GPS" forever.
      final anchorMs =
          _lastAcceptedFixAtMs == 0 ? _startedAtMs : _lastAcceptedFixAtMs;
      final stalledForMs = anchorMs == 0 ? 0 : nowMs - anchorMs;
      final recovery = _dropStreak >= 5 &&
          stalledForMs > 45000 &&
          rawAgeMs > -60000 &&
          rawAgeMs < 15000;
      if (recovery) {
        _clockSkewMs = futureByMs;
        _offSamples
          ..clear()
          ..add(futureByMs);
      }
      // Pull the (possibly future-dated) GPS timestamp BACK into the
      // device clock domain. v1.3.5 wrongly ADDED the skew here, doubling
      // the apparent future offset and rejecting every fix.
      final fixTsMs = rawTsMs - _clockSkewMs;
      final fixAgeMs = nowMs - fixTsMs;
      final inGate = fixAgeMs >= -2000 && fixAgeMs <= maxFixAgeMs;
      if (!inGate && !recovery) {
        _dropStreak++;
        debugPrint('CONTROLLER: dropped stale/cached fix '
            '(age ${fixAgeMs}ms raw=${rawAgeMs}ms skew=${_clockSkewMs}ms '
            'streak=$_dropStreak acc=${p.accuracy}m)');
        TrackingServiceControl.log('fix dropped: stale/cached '
            'age=${fixAgeMs}ms raw=${rawAgeMs}ms acc=${p.accuracy}m');
        return;
      }
      if (p.isMocked) {
        TrackingServiceControl.log('fix dropped: mocked position');
        return;
      }
      if (recovery) {
        TrackingServiceControl.log('fix accepted in RECOVERY mode after '
            '${(stalledForMs / 1000).toStringAsFixed(0)}s without an '
            'accepted fix (raw_age=${rawAgeMs}ms acc=${p.accuracy}m) — '
            'stale gate bypassed, skew resynced to ${_clockSkewMs}ms');
      }
      // Accepted fix: update health counters (60 s health log + watchdog).
      _fixCount++;
      _lastFixAtMs = nowMs;
      _lastAcceptedFixAtMs = nowMs;
      _dropStreak = 0;
      _lastFixAccM = p.accuracy;
      // v1.4.1: on the FIRST accepted fix — log the measured TTFF, close
      // the network assist window (no longer needed) and persist the fix
      // time for the next AGPS staleness decision.
      if (_fixCount == 1) {
        final ttffS = _startedAtMs == 0 ? 0 : (nowMs - _startedAtMs) / 1000.0;
        final g = _gnss;
        TrackingServiceControl.log('gps: first accepted fix (TTFF) '
            '${ttffS.toStringAsFixed(1)}s acc=${p.accuracy.toStringAsFixed(0)}m '
            'sats=${g == null ? "-" : "${g["used"]}/${g["view"]}"}');
        unawaited(TrackingServiceControl.netAssistStop());
      }
      unawaited(_persistFixTs(nowMs));
      final fix = SnapFix(
        lat: p.latitude,
        lon: p.longitude,
        accuracyM: p.accuracy,
        speedMs: p.speed >= 0 ? p.speed : 0,
        // Normalised (device-domain) timestamp: keeps the snapper's dead
        // reckoning clock (tick vs fix time) free of the device-vs-GPS
        // skew, and the UI staleness display honest.
        timestampMs: fixTsMs,
      );
      _lastSpeedKmh = _speedFor(fix);
      final s = snapper;
      if (s == null) return;
      final r = s.process(fix);
      _last = r;
      _pushState(r);
    } catch (e) {
      debugPrint('CONTROLLER: onFix failed: $e');
    }
  }

  /// Lower median of a non-empty sample list — robust against single wild
  /// outliers, unlike the max-future-forever learning of v1.3.5.
  static int _medianOf(List<int> xs) {
    if (xs.isEmpty) return 0;
    final s = List<int>.from(xs)..sort();
    return s[(s.length - 1) ~/ 2];
  }

  /// Speed for the HUD: prefer the GPS Doppler speed when the receiver
  /// reports one; otherwise derive it from the distance moved between
  /// consecutive fixes divided by the elapsed time (the "speed based on the
  /// 20 s update cadence").
  double _speedFor(SnapFix fix) {
    final gps = fix.speedMs * 3.6;
    final prev = _prevRaw;
    // Always remember the latest fix: previously this was only updated in
    // the derived-speed branch, which was unreachable because _prevRaw
    // started as null and was never assigned anywhere else.
    _prevRaw = ([fix.lat, fix.lon], fix.timestampMs);
    if (gps > 0.5 || prev == null || fix.timestampMs <= prev.$2) {
      return gps;
    }
    final dtS = (fix.timestampMs - prev.$2) / 1000.0;
    final distM = haversineM(prev.$1[0], prev.$1[1], fix.lat, fix.lon);
    final derived = distM / dtS * 3.6;
    // light smoothing between cadence updates
    return _lastSpeedKmh * 0.4 + derived * 0.6;
  }

  void _pushState(SnapResult r) {
    try {
      final m = _stateToMap(r);
      _stateCtrl?.add(m);
      // Arrival-alarm hook (guarded: one bad evaluation must never affect
      // tracking itself).
      final hook = onStateUpdate;
      if (hook != null) {
        try {
          hook(m);
        } catch (e) {
          debugPrint('CONTROLLER: state hook failed: $e');
        }
      }
      for (final h in List.of(_stateHooks)) {
        try {
          h(m);
        } catch (e) {
          debugPrint('CONTROLLER: extra state hook failed: $e');
        }
      }
    } catch (e) {
      debugPrint('CONTROLLER: pushState failed: $e');
    }
  }

  Map<String, dynamic> _stateToMap(SnapResult r) {
    final c = corridor;
    List<double> snapped = const [0.0, 0.0];
    if (c != null) {
      try {
        snapped = c.pkToLatLng(r.pkM);
      } catch (_) {}
    }
    final m = <String, dynamic>{
      'status': r.status.name,
      'info': r.info,
      'pk_m': r.pkM,
      'pk_formatted': formatPk(r.pkM + _settings.pkOffsetM),
      'offset_m': r.offsetM,
      'estimated': r.estimated,
      'direction': r.direction.name,
      'headingDeg': r.headingDeg,
      'raw_lat': r.lastRawLat,
      'raw_lon': r.lastRawLon,
      'accuracy_m': r.lastAccuracyM,
      'snapped_lat': snapped[0],
      'snapped_lon': snapped[1],
      'speed_kmh': _lastSpeedKmh,
      'eta_min': _etaMin(r),
      'next_station': r.nextStation?.name ?? '',
      'next_station_ar': r.nextStation?.nameAr ?? '',
      'next_station_pk_m': r.nextStation?.pkM ?? 0,
      'distance_to_next_km': r.distanceToNextKm,
      'queued': outbox?.length ?? 0,
      'timestamp': r.timestampMs,
    };
    // v1.4.0: pass the keeper's approximate position through while no real
    // fix exists yet (keeper is stopped during tracking, so its last fix
    // covers the acquisition window; dropped once stale — the UI never
    // shows a position older than ~2 minutes).
    final k = _keeperLast;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (k != null && nowMs - k.timestamp.millisecondsSinceEpoch <= 120000) {
      m['approx_lat'] = k.latitude;
      m['approx_lon'] = k.longitude;
      m['approx_acc_m'] = k.accuracy;
      m['approx_ts'] = nowMs;
    } else {
      // v1.4.1: on a COLD app start the keeper never ran — fall back to the
      // network-assist fix for the approximate position slot (also fresh-
      // gated to ~2 min, so the UI never shows a stale point).
      final n = _netFix;
      final ageMs = n == null ? -1 : ((n['age_ms'] as num?)?.toInt() ?? -1);
      final nlat = (n?['lat'] as num?)?.toDouble() ?? 0.0;
      if (n != null && nlat != 0 && ageMs >= 0 && ageMs <= 120000) {
        m['approx_lat'] = nlat;
        m['approx_lon'] = (n['lon'] as num?)?.toDouble() ?? 0.0;
        m['approx_acc_m'] = (n['acc_m'] as num?)?.toDouble() ?? 0.0;
        m['approx_ts'] = nowMs;
      }
    }
    // v1.4.1: live acquisition telemetry for the HUD banner — real
    // satellite counters + elapsed acquisition time while nothing has been
    // accepted yet.
    final g = _gnss;
    if (g != null) {
      final view = (g['view'] as num?)?.toInt() ?? -1;
      if (view >= 0) {
        m['sats_used'] = (g['used'] as num?)?.toInt() ?? 0;
        m['sats_in_view'] = view;
      }
    }
    if (_running && _startedAtMs != 0 && _lastAcceptedFixAtMs == 0) {
      m['acq_elapsed_s'] = (nowMs - _startedAtMs) / 1000.0;
    }
    return m;
  }

  /// ETA to the next station in minutes (speed over the 20 s cadence).
  double _etaMin(SnapResult r) {
    if (_lastSpeedKmh <= 2 || r.distanceToNextKm <= 0) return 0;
    return r.distanceToNextKm / _lastSpeedKmh * 60;
  }

  Future<void> _broadcast() async {
    final r = _last;
    if (r == null || r.lastRawLat == 0) return;
    final c = corridor;
    if (c == null) return;
    final snc = sync;
    List<double> snapped;
    try {
      snapped = c.pkToLatLng(r.pkM);
    } catch (_) {
      snapped = const [0.0, 0.0];
    }
    _seq++;
    final now = DateTime.now().millisecondsSinceEpoch;
    final payload = Payload(
      sessionId: (snc?.sessionId ?? '').isEmpty ? _deviceId : snc!.sessionId,
      deviceId: _deviceId,
      seq: _seq,
      corridor: 'RE_GHAIa_TADJENANET',
      status: Payload.statusName(r.status),
      direction: Payload.directionName(r.direction),
      rawLocation: {
        'lat': r.lastRawLat,
        'lng': r.lastRawLon,
        'accuracy_m': r.lastAccuracyM,
      },
      snappedLocation: {
        'lat': snapped[0],
        'lng': snapped[1],
        'offset_m': r.offsetM,
      },
      telemetry: {
        'pk_formatted': formatPk(r.pkM + _settings.pkOffsetM),
        'pk_m': r.pkM + _settings.pkOffsetM,
        'distance_from_reghaia_m': r.pkM,
        'speed_kmh': _lastSpeedKmh,
        'bearing_deg': 0,
        'next_station': r.nextStation?.name ?? '',
        'next_station_ar': r.nextStation?.nameAr ?? '',
        'distance_to_next_station_km': r.distanceToNextKm,
        'info': r.info,
      },
      queued: false,
      fixTimestampUtc: r.timestampMs,
      sentTimestampUtc: now,
    );
    if (snc == null) {
      // No sync stack (init failed): skip broadcasting entirely.
      return;
    }
    // v1.3.1: the PUT itself is the connectivity probe — no raw-socket check
    // (TCP :53 is blocked on some Algerian mobile networks, which used to
    // silently push every update into the outbox). broadcast() enqueues on
    // failure and the flush loop retries every 30 s.
    try {
      final ok = await snc.broadcast(payload.toJson());
      TrackingServiceControl.log(
          'sync: seq=$_seq sent=$ok outbox=${outbox?.length ?? 0}');
    } catch (e) {
      debugPrint('CONTROLLER: broadcast error: $e');
      TrackingServiceControl.log('sync: seq=$_seq error: $e');
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('last_seq', _seq);
    } catch (_) {}
  }

  String _newDeviceId(SharedPreferences prefs) {
    final id = 'dev-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    prefs.setString('device_id', id);
    return id;
  }
}
