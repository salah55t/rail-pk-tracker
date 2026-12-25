/// Arrival alarm service (v1.4.6: MULTIPLE alarms + per-alarm ringtone,
/// volume and message). Rings when the train approaches any armed target
/// and (optionally) sends an SMS.
///
/// Architecture (mirrors the crash-fix philosophy of TrackingController):
///   - Evaluation runs on the position updates that ALREADY flow into the
///     app while tracking is active (the TrackingController pushes every
///     snap state ~1 Hz). No second GPS stream, no background isolate.
///   - The alarm sound/vibration/screen-wake and the SMS send live in the
///     native layer (AlarmSupport.kt) behind a guarded MethodChannel: every
///     call is try/catch'd and a failure can only degrade the alarm (e.g.
///     no sound) — it can never crash the app.
///   - State is persisted in SharedPreferences (`alarms_v2` JSON list) so
///     armed alarms survive an app restart. The v1 single-alarm keys are
///     migrated automatically on first load.
library;

import 'dart:async';

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'alarm_logic.dart';

/// What happened to the SMS part when the alarm fired.
enum AlarmSmsStatus { notRequested, queued, failed, noPermission }

/// One ringtone offered by the device (native RingtoneManager, alarm type).
class RingtoneOption {
  final String title;
  final String uri;
  const RingtoneOption({required this.title, required this.uri});
}

/// One armed alarm: its config + the live state machine + the live distance.
class ArmedAlarm {
  final String id;
  final ArrivalAlarmConfig config;
  final ArrivalAlarmLogic logic;

  /// Live distance to the target (meters), null until a fix arrives.
  double? distanceM;

  ArmedAlarm({required this.id, required this.config})
      : logic = ArrivalAlarmLogic(config)..reset();

  String get label => config.stationNameAr.isNotEmpty
      ? config.stationNameAr
      : config.stationNameFr;
}

class ArrivalAlarmEvent {
  final String stationLabel; // display name at fire time
  final double stationPkM;
  final DateTime firedAt;
  final String phone;
  final String message;
  final AlarmSmsStatus smsStatus;
  final String? smsError;

  const ArrivalAlarmEvent({
    required this.stationLabel,
    required this.stationPkM,
    required this.firedAt,
    required this.phone,
    required this.message,
    required this.smsStatus,
    this.smsError,
  });
}

class ArrivalAlarmService extends ChangeNotifier {
  static const _ch = MethodChannel('dz.railpk.rail_pk_tracker/alarm');

  // Legacy v1 keys (read once for migration).
  static const _kArmed = 'alarm_armed';
  static const _kOsmId = 'alarm_osm_id';
  static const _kNameAr = 'alarm_name_ar';
  static const _kNameFr = 'alarm_name_fr';
  static const _kLat = 'alarm_lat';
  static const _kLon = 'alarm_lon';
  static const _kPk = 'alarm_pk_m';
  static const _kThreshold = 'alarm_threshold_m';
  static const _kSms = 'alarm_sms_enabled';
  static const _kPhone = 'alarm_phone';
  static const _kMsg = 'alarm_message';

  /// v2 storage: the whole armed list as one JSON blob.
  static const _kAlarmsV2 = 'alarms_v2';

  /// Hard cap so the HUD stays readable and evaluation stays cheap.
  static const int maxAlarms = 6;

  final List<ArmedAlarm> _alarms = [];
  bool _loaded = false;

  /// Set when an alarm fires; consumed by the UI which shows the
  /// full-screen alert page, then cleared via [dismissAlert].
  ArrivalAlarmEvent? pendingEvent;

  /// Last fired event (kept for the "last event" card in the setup screen).
  ArrivalAlarmEvent? lastEvent;

  bool get isArmed => _alarms.isNotEmpty;
  bool get loaded => _loaded;

  /// Armed alarms (nearest-distance ordering is the UI's job).
  List<ArmedAlarm> get alarms => List.unmodifiable(_alarms);
  int get armedCount => _alarms.length;

  /// Nearest armed alarm (null when none armed) — powers the HUD line.
  ArmedAlarm? get nearest {
    ArmedAlarm? best;
    var bestD = double.infinity;
    for (final a in _alarms) {
      final d = a.distanceM;
      if (d != null && d < bestD) {
        bestD = d;
        best = a;
      }
    }
    return best ?? (_alarms.isEmpty ? null : _alarms.first);
  }

  /// Live distance to the nearest target (meters) — HUD compatibility.
  double? get distanceM => nearest?.distanceM;

  /// Config of the nearest armed alarm (compatibility for simple callers).
  ArrivalAlarmConfig? get config => nearest?.config;

  /// Entry point called by [TrackingController.onStateUpdate] on every snap
  /// state push (~1 Hz while tracking). Fully guarded: a failure here can
  /// never affect tracking.
  void evaluateState(Map<String, dynamic> state) {
    try {
      if (_alarms.isEmpty) return;
      final lat = (state['raw_lat'] as num?)?.toDouble();
      final lon = (state['raw_lon'] as num?)?.toDouble();
      if (lat == null || lon == null || (lat == 0 && lon == 0)) {
        var changed = false;
        for (final a in _alarms) {
          if (a.distanceM != null) {
            a.distanceM = null;
            changed = true;
          }
        }
        if (changed) notifyListeners();
        return;
      }
      String? firedId;
      var changed = false;
      for (final a in _alarms) {
        final d = a.logic.distanceToStationM(lat, lon);
        if (a.distanceM == null || (a.distanceM! - d).abs() > 5) changed = true;
        a.distanceM = d;
        if (firedId == null && a.logic.evaluate(lat: lat, lon: lon) == AlarmEval.fired) {
          firedId = a.id;
        }
      }
      // Nearest-first ordering for the UI list.
      _alarms.sort((x, y) {
        final dx = x.distanceM ?? double.infinity;
        final dy = y.distanceM ?? double.infinity;
        return dx.compareTo(dy);
      });
      if (firedId != null) {
        final fired = _alarms.firstWhere((a) => a.id == firedId,
            orElse: () => _alarms.first);
        _alarms.remove(fired);
        // Fire-and-forget: evaluateState runs on the snap-state path and
        // must never await (the alarm side-effects are async by design).
        unawaited(_fire(fired.config));
        return;
      }
      if (changed) notifyListeners();
    } catch (e) {
      debugPrint('ALARM: evaluate failed: $e');
    }
  }

  /// Arms a NEW alarm (the list supports several at once). Returns null on
  /// success or an error code string for the UI ('invalid_phone',
  /// 'max_alarms').
  Future<String?> arm(ArrivalAlarmConfig config) async {
    try {
      final phone = config.smsEnabled
          ? ArrivalAlarmLogic.normalizePhone(config.phone)
          : '';
      if (config.smsEnabled && phone.isEmpty) return 'invalid_phone';
      if (_alarms.length >= maxAlarms) return 'max_alarms';
      final cfg = ArrivalAlarmConfig(
        stationOsmId: config.stationOsmId,
        stationNameAr: config.stationNameAr,
        stationNameFr: config.stationNameFr,
        stationLat: config.stationLat,
        stationLon: config.stationLon,
        stationPkM: config.stationPkM,
        thresholdM: config.thresholdM,
        soundEnabled: config.soundEnabled,
        smsEnabled: config.smsEnabled && phone.isNotEmpty,
        phone: phone,
        messageTemplate: config.messageTemplate,
        ringtoneUri: config.ringtoneUri,
        volumePct: config.volumePct,
      );
      final a = ArmedAlarm(
        id: 'al_${DateTime.now().millisecondsSinceEpoch}',
        config: cfg,
      );
      _alarms.add(a);
      // Newest last; the sort in evaluateState re-orders by distance anyway.
      pendingEvent = null;
      await _persist();
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('ALARM: arm failed: $e');
      return 'arm_failed';
    }
  }

  /// Removes ONE armed alarm (by id).
  Future<void> removeAlarm(String id) async {
    final n = _alarms.length;
    _alarms.removeWhere((a) => a.id == id);
    if (_alarms.length == n) return;
    await _persist();
    notifyListeners();
  }

  /// Removes every armed alarm (the old "disarm" semantics).
  Future<void> disarm() async {
    if (_alarms.isEmpty) return;
    _alarms.clear();
    pendingEvent = null;
    await _persist();
    notifyListeners();
  }

  /// Stops the native ringer (sound + vibration + wake lock + notification).
  Future<void> stopRinger() async {
    try {
      await _ch.invokeMethod('stopRinger').timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// Plays the chosen ringtone for ~3 s at the chosen volume (native, no
  /// notification/vibration) so the user can preview before arming.
  Future<void> testSound(String ringtoneUri, int volumePct) async {
    try {
      await _ch.invokeMethod('testSound', {
        'soundUri': ringtoneUri,
        'volumePct': volumePct,
      }).timeout(const Duration(seconds: 3));
    } catch (_) {}
  }

  /// Device alarm ringtones (native RingtoneManager). Empty list = the
  /// picker falls back to the single "system default" option.
  Future<List<RingtoneOption>> listRingtones() async {
    try {
      final r = await _ch
          .invokeMethod<List<dynamic>>('listRingtones')
          .timeout(const Duration(seconds: 5));
      return (r ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .where((e) => (e['uri'] as String? ?? '').isNotEmpty)
          .map((e) => RingtoneOption(
                title: e['title'] as String? ?? '',
                uri: e['uri'] as String,
              ))
          .toList();
    } catch (e) {
      debugPrint('ALARM: listRingtones failed: $e');
      return const [];
    }
  }

  /// Clears the pending alert (called when the alert page closes).
  void dismissAlert() {
    pendingEvent = null;
    notifyListeners();
  }

  /// Native SMS permission state (true/false/null on channel failure).
  Future<bool?> hasSmsPermission() async {
    try {
      return await _ch
          .invokeMethod<bool>('hasSmsPermission')
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      return null;
    }
  }

  /// Requests SEND_SMS at arm time so the automatic send works when the
  /// alarm fires. Returns true when granted.
  Future<bool> requestSmsPermission() async {
    try {
      final r = await _ch
          .invokeMethod<bool>('requestSmsPermission')
          .timeout(const Duration(seconds: 10));
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens the SMS app with the number + message prefilled (fallback when
  /// SEND_SMS is not granted). Returns true when the app could be opened.
  Future<bool> openSmsComposer(String phone, String message) async {
    try {
      final r = await _ch.invokeMethod<bool>('openSmsComposer', {
        'phone': phone,
        'message': message,
      }).timeout(const Duration(seconds: 5));
      return r ?? false;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------

  Future<void> _fire(ArrivalAlarmConfig cfg) async {
    // One-shot: the fired alarm is already removed by the caller.
    try {
      await _persist();
    } catch (_) {}

    final label = cfg.stationNameAr.isNotEmpty ? cfg.stationNameAr : cfg.stationNameFr;
    final pk = _formatPk(cfg.stationPkM);
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final msg = ArrivalAlarmLogic.composeMessage(
        cfg.messageTemplate, label, pk, '$hh:$mm');

    // Sound + wake + bring-to-front (native, fully guarded) with the
    // PER-ALARM ringtone and volume (v1.4.6).
    if (cfg.soundEnabled) {
      try {
        await _ch.invokeMethod('startRinger', {
          'title': label,
          'body': msg,
          'soundUri': cfg.ringtoneUri,
          'volumePct': cfg.volumePct,
        }).timeout(const Duration(seconds: 5));
      } catch (e) {
        debugPrint('ALARM: ringer start failed: $e');
      }
    }

    var smsStatus = AlarmSmsStatus.notRequested;
    String? smsError;
    if (cfg.smsEnabled) {
      final hasPerm = await hasSmsPermission();
      if (hasPerm == true) {
        final r = await _sendSms(cfg.phone, msg);
        if (r != null && r['ok'] == true) {
          smsStatus = AlarmSmsStatus.queued;
        } else {
          smsStatus = AlarmSmsStatus.failed;
          smsError = (r != null ? r['error'] as String? : null) ?? 'send_failed';
          // Graceful fallback: open the SMS app instead.
          unawaited(openSmsComposer(cfg.phone, msg));
        }
      } else {
        // No SEND_SMS permission: open the SMS app with everything filled —
        // one tap on "send" and the message goes out.
        smsStatus = AlarmSmsStatus.noPermission;
        unawaited(openSmsComposer(cfg.phone, msg));
      }
    }

    pendingEvent = ArrivalAlarmEvent(
      stationLabel: label,
      stationPkM: cfg.stationPkM,
      firedAt: now,
      phone: cfg.phone,
      message: msg,
      smsStatus: smsStatus,
      smsError: smsError,
    );
    lastEvent = pendingEvent;
    notifyListeners();
  }

  Future<Map<String, dynamic>?> _sendSms(String phone, String message) async {
    try {
      return await _ch.invokeMethod<Map<String, dynamic>>('sendSms', {
        'phone': phone,
        'message': message,
      }).timeout(const Duration(seconds: 15));
    } catch (e) {
      debugPrint('ALARM: sendSms failed: $e');
      return {'ok': false, 'error': 'channel_failed'};
    }
  }

  // ---------------------------------------------------------------------
  // Persistence (v2 JSON list + v1 migration)
  // ---------------------------------------------------------------------

  Map<String, dynamic> _cfgToJson(ArmedAlarm a) {
    final c = a.config;
    return {
      'id': a.id,
      'osmId': c.stationOsmId,
      'nameAr': c.stationNameAr,
      'nameFr': c.stationNameFr,
      'lat': c.stationLat,
      'lon': c.stationLon,
      'pk': c.stationPkM,
      'threshold': c.thresholdM,
      'sound': c.soundEnabled,
      'ringtoneUri': c.ringtoneUri,
      'volumePct': c.volumePct,
      'sms': c.smsEnabled,
      'phone': c.phone,
      'msg': c.messageTemplate,
      'created': c.createdAtMs,
    };
  }

  ArrivalAlarmConfig _cfgFromJson(Map<String, dynamic> j) => ArrivalAlarmConfig(
        stationOsmId: (j['osmId'] as num?)?.toInt() ?? 0,
        stationNameAr: j['nameAr'] as String? ?? '',
        stationNameFr: j['nameFr'] as String? ?? '',
        stationLat: (j['lat'] as num?)?.toDouble() ?? 0,
        stationLon: (j['lon'] as num?)?.toDouble() ?? 0,
        stationPkM: (j['pk'] as num?)?.toDouble() ?? 0,
        thresholdM: (j['threshold'] as num?)?.toDouble() ?? 1000,
        soundEnabled: j['sound'] != false,
        smsEnabled: j['sms'] == true,
        phone: j['phone'] as String? ?? '',
        messageTemplate: j['msg'] as String? ?? '',
        ringtoneUri: j['ringtoneUri'] as String? ?? '',
        volumePct: (j['volumePct'] as num?)?.toInt() ?? 100,
        createdAtMs: (j['created'] as num?)?.toInt() ?? 0,
      );

  Future<void> _persist() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
          _kAlarmsV2,
          jsonEncode(
              {'v': 2, 'alarms': _alarms.map(_cfgToJson).toList()}));
    } catch (e) {
      debugPrint('ALARM: persist failed: $e');
    }
  }

  /// Restores the armed list (and migrates the legacy single-alarm keys)
  /// after an app restart. Never throws.
  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(_kAlarmsV2);
      if (raw != null && raw.isNotEmpty) {
        final j = jsonDecode(raw);
        final list = (j['alarms'] as List?) ?? const [];
        for (final e in list.whereType<Map>()) {
          try {
            final cfg = _cfgFromJson(e.cast<String, dynamic>());
            if (cfg.stationLat != 0 || cfg.stationLon != 0) {
              _alarms.add(ArmedAlarm(
                id: (e['id'] as String?)?.isNotEmpty == true
                    ? e['id'] as String
                    : 'al_${(e['created'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch}',
                config: cfg,
              ));
            }
          } catch (_) {
            // one broken row must not lose the others
          }
        }
      } else if (p.getBool(_kArmed) == true) {
        // v1 → v2 migration: the single armed alarm becomes a list entry.
        final cfg = ArrivalAlarmConfig(
          stationOsmId: p.getInt(_kOsmId) ?? 0,
          stationNameAr: p.getString(_kNameAr) ?? '',
          stationNameFr: p.getString(_kNameFr) ?? '',
          stationLat: p.getDouble(_kLat) ?? 0,
          stationLon: p.getDouble(_kLon) ?? 0,
          stationPkM: p.getDouble(_kPk) ?? 0,
          thresholdM: p.getDouble(_kThreshold) ?? 1000,
          soundEnabled: true,
          smsEnabled: p.getBool(_kSms) ?? false,
          phone: p.getString(_kPhone) ?? '',
          messageTemplate: p.getString(_kMsg) ?? '',
        );
        if (cfg.stationLat != 0 || cfg.stationLon != 0) {
          _alarms.add(ArmedAlarm(
            id: 'al_${DateTime.now().millisecondsSinceEpoch}',
            config: cfg,
          ));
          await _persist();
        }
        await p.setBool(_kArmed, false);
      }
    } catch (e) {
      debugPrint('ALARM: load failed: $e');
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  /// PK formatting identical to geo_utils.formatPk (kept local to avoid
  /// importing the whole geo utils set into the UI tree).
  static String _formatPk(double meters) {
    final m = meters < 0 ? 0 : meters;
    final km = m ~/ 1000;
    final rem = (m - km * 1000).round();
    final kmSafe = rem >= 1000 ? km + 1 : km;
    final remSafe = rem >= 1000 ? 0 : rem;
    return 'PK ${kmSafe.toString().padLeft(3, '0')}+${remSafe.toString().padLeft(3, '0')}';
  }
}
