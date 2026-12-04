/// Broadcast payload — schema v1 (spec section 6).
library;

import '../models/train_state.dart';

class Payload {
  final String sessionId;
  final String deviceId;
  final int seq;
  final String corridor; // "RE_GHAIa_TADJENANET"
  final String status; // TrackStatus name
  final String direction; // TrainDirection name
  final Map<String, double> rawLocation; // lat, lng, accuracy_m
  final Map<String, double> snappedLocation; // lat, lng, offset_m
  final Map<String, dynamic> telemetry;
  final bool queued;
  final int fixTimestampUtc;
  final int sentTimestampUtc;

  const Payload({
    required this.sessionId,
    required this.deviceId,
    required this.seq,
    required this.corridor,
    required this.status,
    required this.direction,
    required this.rawLocation,
    required this.snappedLocation,
    required this.telemetry,
    required this.queued,
    required this.fixTimestampUtc,
    required this.sentTimestampUtc,
  });

  Map<String, dynamic> toJson() => {
        'schema': 1,
        'session_id': sessionId,
        'device_id': deviceId,
        'seq': seq,
        'corridor': corridor,
        'status': status,
        'direction': direction,
        'raw_location': rawLocation,
        'snapped_location': snappedLocation,
        'telemetry': telemetry,
        'queued': queued,
        'fix_timestamp_utc': fixTimestampUtc,
        'sent_timestamp_utc': sentTimestampUtc,
      };

  factory Payload.fromJson(Map<String, dynamic> j) => Payload(
        sessionId: (j['session_id'] ?? '') as String,
        deviceId: (j['device_id'] ?? '') as String,
        seq: (j['seq'] ?? 0) as int,
        corridor: (j['corridor'] ?? '') as String,
        status: (j['status'] ?? 'noFix') as String,
        direction: (j['direction'] ?? 'stopped') as String,
        rawLocation: Map<String, double>.from((j['raw_location'] ?? {}) as Map),
        snappedLocation: Map<String, double>.from((j['snapped_location'] ?? {}) as Map),
        telemetry: Map<String, dynamic>.from((j['telemetry'] ?? {}) as Map),
        queued: (j['queued'] ?? false) as bool,
        fixTimestampUtc: (j['fix_timestamp_utc'] ?? 0) as int,
        sentTimestampUtc: (j['sent_timestamp_utc'] ?? 0) as int,
      );

  static String statusName(TrackStatus s) => s.name;
  static String directionName(TrainDirection d) => d.name;
  static TrackStatus statusOf(String s) =>
      TrackStatus.values.firstWhere((e) => e.name == s, orElse: () => TrackStatus.noFix);
  static TrainDirection directionOf(String d) =>
      TrainDirection.values.firstWhere((e) => e.name == d, orElse: () => TrainDirection.stopped);
}
