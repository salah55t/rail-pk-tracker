import 'package:flutter_test/flutter_test.dart';

import 'package:rail_pk_tracker/models/payload.dart';

Payload sample() => Payload(
      sessionId: 's-dev1-1',
      deviceId: 'dev1',
      seq: 42,
      corridor: 'RE_GHAIa_TADJENANET',
      status: 'onTrack',
      direction: 'eastbound',
      rawLocation: {'lat': 36.5, 'lng': 4.6, 'accuracy_m': 7.5},
      snappedLocation: {'lat': 36.5001, 'lng': 4.6, 'offset_m': 12.3},
      telemetry: {
        'pk_formatted': 'PK 050+000',
        'distance_from_reghaia_m': 50000.0,
        'speed_kmh': 84.0,
        'next_station': 'Bouira',
        'distance_to_next_station_km': 3.2,
      },
      queued: false,
      fixTimestampUtc: 1700000000000,
      sentTimestampUtc: 1700000001000,
    );

void main() {
  test('schema v1 roundtrip preserves all fields', () {
    final p = sample();
    final j = p.toJson();
    expect(j['schema'], 1);
    final p2 = Payload.fromJson(Map<String, dynamic>.from(j));
    expect(p2.sessionId, p.sessionId);
    expect(p2.deviceId, p.deviceId);
    expect(p2.seq, 42);
    expect(p2.corridor, p.corridor);
    expect(p2.status, p.status);
    expect(p2.direction, p.direction);
    expect(p2.rawLocation['lat'], 36.5);
    expect(p2.snappedLocation['offset_m'], 12.3);
    expect(p2.telemetry['pk_formatted'], 'PK 050+000');
    expect(p2.queued, false);
    expect(p2.fixTimestampUtc, p.fixTimestampUtc);
    expect(p2.sentTimestampUtc, p.sentTimestampUtc);
  });

  test('status/direction enum mapping is total', () {
    for (final s in ['onTrack', 'offTrack', 'estimated', 'lowAccuracy', 'noFix', 'stopped']) {
      expect(Payload.statusOf(s).name, s);
    }
    expect(Payload.statusOf('garbage'), Payload.statusOf('noFix'));
    expect(Payload.directionOf('eastbound'), Payload.directionOf('eastbound'));
    expect(Payload.directionOf('???'), Payload.directionOf('stopped'));
  });

  test('json is serializable to string', () {
    expect(sample().toJson().toString(), isNotEmpty);
  });
}
