/// Arrival alarm service: rings when the train approaches the target
/// station and (optionally) sends an SMS to a chosen phone number.
///
/// Architecture (mirrors the crash-fix philosophy of TrackingController):
///   - Evaluation runs on the position updates that ALREADY flow into the
///     app while tracking is active (the TrackingController pushes every
///     snap state ~1 Hz). No second GPS stream, no background isolate.
///   - The alarm sound/vibration/screen-wake and the SMS send live in the
///     native layer (AlarmSupport.kt) behind a guarded MethodChannel: every
///     call is try/catch'd and a failure can only degrade the alarm (e.g.
///     no sound) — it can never crash the app.
///   - State is persisted in SharedPreferences so an armed alarm survives
///     an app restart (it resumes watching as soon as tracking restarts).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'alarm_logic.dart';

/// What happened to the SMS part when the alarm fired.
enum AlarmSmsStatus { notRequested, queued, failed, composer, noPermission }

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

  // SharedPreferences keys.
  static const _kArmed = 'alarm_armed';
  static const _kOsmId = 'alarm_osm_id';
  static const _kNameAr = 'alarm_name_ar';
  static const _kNameFr = 'alarm_name_fr';
  static const _kLat = 'alarm_lat';
  static const _kLon = 'alarm_lon';
  static const _kPk = 'alarm_pk_m';
  static const _kThreshold = 'alarm_threshold_m';
  static const _kSound = 'alarm_sound';
  static const _kSms = 'alarm_sms_enabled';
  static const _kPhone = 'alarm_phone';
  static const _kMsg = 'alarm_message';

  ArrivalAlarmLogic? _logic;
  bool _loaded = false;
  bool _soundEnabled = true;
  bool _smsEnabled = false;
  String _phone = '';
  String _messageTemplate = '';
  double _thresholdM = 1000;

  /// Live distance to the target (meters) — updated by the position hook
  /// while armed; null when no fix is available yet.
  double? distanceM;

  /// Set when the alarm fires; consumed by the UI which shows the
  /// full-screen alert page, then cleared via [dismissAlert].
  ArrivalAlarmEvent? pendingEvent;

  /// Last fired event (kept for the "last event" card in the setup screen).
  ArrivalAlarmEvent? lastEvent;

  bool get isArmed => _logic != null && !_logic!.fired;
  bool get loaded => _loaded;
  bool get soundEnabled => _soundEnabled;
  bool get smsEnabled => _smsEnabled;
  String get phone => _phone;
  String get messageTemplate => _messageTemplate;
  double get thresholdM => _thresholdM;

  /// Station info of the current (or last) armed config — for the UI.
  ArrivalAlarmConfig? get config => _logic?.config;

  /// Entry point called by [TrackingController.onStateUpdate] on every snap
  /// state push (~1 Hz while tracking). Fully guarded: a failure here can
  /// never affect tracking.
  void evaluateState(Map<String, dynamic> state) {
    try {
      final logic = _logic;
      if (logic == null || logic.fired) return;
      // NOTE: no boolean alias for the null check — Dart only promotes the
      // locals when they are checked directly in the condition.
      final lat = (state['raw_lat'] as num?)?.toDouble();
      final lon = (state['raw_lon'] as num?)?.toDouble();
      if (lat == null || lon == null || (lat == 0 && lon == 0)) {
        if (distanceM != null) {
          distanceM = null;
          notifyListeners();
        }
        return;
      }
      final d = logic.distanceToStationM(lat, lon);
      final changed = distanceM == null || (distanceM! - d).abs() > 5;
      distanceM = d;
      final r = logic.evaluate(lat: lat, lon: lon);
      if (r == AlarmEval.fired) {
        unawaited(_fire());
      } else if (changed && !logic.fired) {
        notifyListeners();
      }
    } catch (e) {
      debugPrint('ALARM: evaluate failed: $e');
    }
  }

  /// Arms the alarm with a new configuration. Returns null on success or an
  /// error code string for the UI ('invalid_phone').
  Future<String?> arm(ArrivalAlarmConfig config) async {
    try {
      final phone = config.smsEnabled
          ? ArrivalAlarmLogic.normalizePhone(config.phone)
          : '';
      if (config.smsEnabled && phone.isEmpty) return 'invalid_phone';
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
      );
      _logic = ArrivalAlarmLogic(cfg);
      _logic!.reset();
      distanceM = null;
      _soundEnabled = cfg.soundEnabled;
      _smsEnabled = cfg.smsEnabled;
      _phone = cfg.phone;
      _messageTemplate = cfg.messageTemplate;
      _thresholdM = cfg.thresholdM;
      pendingEvent = null;
      await _persist(armed: true, cfg: cfg);
      notifyListeners();
      return null;
    } catch (e) {
      debugPrint('ALARM: arm failed: $e');
      return 'arm_failed';
    }
  }

  /// Disarms (stops watching, no ringer change — the ringer only runs with
  /// the alert page open).
  Future<void> disarm() async {
    _logic = null;
    distanceM = null;
    pendingEvent = null;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kArmed, false);
    } catch (_) {}
    notifyListeners();
  }

  /// Stops the native ringer (sound + vibration + wake lock + notification).
  Future<void> stopRinger() async {
    try {
      await _ch.invokeMethod('stopRinger').timeout(const Duration(seconds: 3));
    } catch (_) {}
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

  Future<void> _fire() async {
    final cfg = _logic?.config;
    if (cfg == null) return;
    // One-shot: disarm immediately so nothing re-fires.
    _logic = null;
    distanceM = null;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kArmed, false);
    } catch (_) {}

    final label = cfg.stationNameAr.isNotEmpty ? cfg.stationNameAr : cfg.stationNameFr;
    final pk = _formatPk(cfg.stationPkM);
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final msg = ArrivalAlarmLogic.composeMessage(
        cfg.messageTemplate, label, pk, '$hh:$mm');

    // Sound + wake + bring-to-front (native, fully guarded).
    if (cfg.soundEnabled) {
      try {
        await _ch.invokeMethod('startRinger', {
          'title': label,
          'body': msg,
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

  Future<void> _persist({required bool armed, ArrivalAlarmConfig? cfg}) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kArmed, armed);
      if (cfg != null) {
        await p.setInt(_kOsmId, cfg.stationOsmId);
        await p.setString(_kNameAr, cfg.stationNameAr);
        await p.setString(_kNameFr, cfg.stationNameFr);
        await p.setDouble(_kLat, cfg.stationLat);
        await p.setDouble(_kLon, cfg.stationLon);
        await p.setDouble(_kPk, cfg.stationPkM);
        await p.setDouble(_kThreshold, cfg.thresholdM);
        await p.setBool(_kSound, cfg.soundEnabled);
        await p.setBool(_kSms, cfg.smsEnabled);
        await p.setString(_kPhone, cfg.phone);
        await p.setString(_kMsg, cfg.messageTemplate);
      }
    } catch (e) {
      debugPrint('ALARM: persist failed: $e');
    }
  }

  /// Restores the last configuration (and an armed-not-yet-fired alarm)
  /// after an app restart. Never throws.
  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      _soundEnabled = p.getBool(_kSound) ?? true;
      _smsEnabled = p.getBool(_kSms) ?? false;
      _phone = p.getString(_kPhone) ?? '';
      _messageTemplate = p.getString(_kMsg) ?? '';
      _thresholdM = p.getDouble(_kThreshold) ?? 1000;
      final armed = p.getBool(_kArmed) ?? false;
      if (armed) {
        final cfg = ArrivalAlarmConfig(
          stationOsmId: p.getInt(_kOsmId) ?? 0,
          stationNameAr: p.getString(_kNameAr) ?? '',
          stationNameFr: p.getString(_kNameFr) ?? '',
          stationLat: p.getDouble(_kLat) ?? 0,
          stationLon: p.getDouble(_kLon) ?? 0,
          stationPkM: p.getDouble(_kPk) ?? 0,
          thresholdM: p.getDouble(_kThreshold) ?? 1000,
          soundEnabled: _soundEnabled,
          smsEnabled: _smsEnabled,
          phone: _phone,
          messageTemplate:
              _messageTemplate.isNotEmpty ? _messageTemplate : '',
        );
        if (cfg.stationLat != 0 || cfg.stationLon != 0) {
          _logic = ArrivalAlarmLogic(cfg);
          _logic!.reset();
        }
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
