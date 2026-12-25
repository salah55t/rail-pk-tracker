/// Pure, testable core of the arrival-alarm feature (no Flutter / plugin
/// imports). The [ArrivalAlarmService] wraps this with persistence, the GPS
/// hook and the platform calls.
///
/// Behavior contract:
///   - The alarm fires when the RAW GPS position comes within
///     [ArrivalAlarmConfig.thresholdM] of the target station.
///   - EDGE-TRIGGERED: it fires only on the transition OUTSIDE -> INSIDE.
///     If the train is already inside the zone when the alarm is armed,
///     nothing rings until the train leaves the zone and approaches again
///     (prevents an instant ring while parked at the target station).
///   - 2 consecutive in-zone fixes are required so one noisy fix can never
///     fire the alarm alone.
library;

import 'geo_utils.dart';

class ArrivalAlarmConfig {
  final int stationOsmId;
  final String stationNameAr;
  final String stationNameFr;
  final double stationLat;
  final double stationLon;
  final double stationPkM;
  final double thresholdM;
  final bool soundEnabled;
  final bool smsEnabled;
  final String phone;
  final String messageTemplate;

  /// v1.4.6: per-alarm ringtone (native content URI from RingtoneManager;
  /// empty string = the device default alarm sound) and volume (10..100 %
  /// of the alarm stream, 100 = full volume).
  final String ringtoneUri;
  final int volumePct;

  /// Creation timestamp (ms) — keeps the persisted list stable across
  /// restarts and serves as a fallback id.
  final int createdAtMs;

  const ArrivalAlarmConfig({
    required this.stationOsmId,
    required this.stationNameAr,
    required this.stationNameFr,
    required this.stationLat,
    required this.stationLon,
    required this.stationPkM,
    required this.thresholdM,
    required this.soundEnabled,
    required this.smsEnabled,
    required this.phone,
    required this.messageTemplate,
    this.ringtoneUri = '',
    this.volumePct = 100,
    this.createdAtMs = 0,
  });
}

/// Result of evaluating one position fix against the armed alarm.
enum AlarmEval { idle, inside, fired }

class ArrivalAlarmLogic {
  /// Consecutive in-zone fixes required before firing.
  static const int confirmSamples = 2;

  ArrivalAlarmLogic(this.config);

  ArrivalAlarmConfig config;

  /// Set when a fix lands OUTSIDE the zone — the alarm can only fire after
  /// at least one outside sample was seen while armed.
  bool outsideSeen = false;

  int _insideStreak = 0;
  bool _fired = false;

  bool get fired => _fired;

  /// Distance in meters from a raw GPS fix to the target station.
  double distanceToStationM(double lat, double lon) =>
      haversineM(lat, lon, config.stationLat, config.stationLon);

  /// Feed one raw position fix. Returns [AlarmEval.fired] exactly once per
  /// arming cycle. `null` position (no fix) returns [AlarmEval.idle].
  AlarmEval evaluate({double? lat, double? lon}) {
    if (_fired || lat == null || lon == null || (lat == 0 && lon == 0)) {
      return AlarmEval.idle;
    }
    final d = distanceToStationM(lat, lon);
    if (d > config.thresholdM) {
      outsideSeen = true;
      _insideStreak = 0;
      return AlarmEval.idle;
    }
    // Inside the zone.
    _insideStreak++;
    if (!outsideSeen) {
      // Armed while already inside: wait for a leave-then-return cycle.
      return AlarmEval.inside;
    }
    if (_insideStreak >= confirmSamples) {
      _fired = true;
      return AlarmEval.fired;
    }
    return AlarmEval.inside;
  }

  /// Resets the per-arming state (called when the alarm is armed again).
  void reset() {
    outsideSeen = false;
    _insideStreak = 0;
    _fired = false;
  }

  /// Renders the SMS/notify message from the user template. Supported
  /// tokens: {station}, {pk}, {time}. Unknown tokens are left untouched.
  static String composeMessage(
      String template, String stationName, String pkFormatted, String timeText) {
    return template
        .replaceAll('{station}', stationName)
        .replaceAll('{pk}', pkFormatted)
        .replaceAll('{time}', timeText);
  }

  /// Phone-number normalization: strip spaces/dashes/parentheses, keep
  /// digits and a leading +. Returns an empty string when the result cannot
  /// be a dialable number.
  static String normalizePhone(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\s\-\(\)\.]'), '');
    final ok = RegExp(r'^\+?\d{6,15}$').hasMatch(cleaned);
    return ok ? cleaned : '';
  }
}
