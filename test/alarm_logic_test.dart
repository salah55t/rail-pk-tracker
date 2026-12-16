import 'package:flutter_test/flutter_test.dart';

import 'package:rail_pk_tracker/services/alarm_logic.dart';
import 'package:rail_pk_tracker/services/geo_utils.dart';

ArrivalAlarmConfig cfg({double thresholdM = 1000}) => ArrivalAlarmConfig(
      stationOsmId: 123,
      stationNameAr: 'بوسويل',
      stationNameFr: 'Boutouil',
      stationLat: 36.7,
      stationLon: 4.0,
      stationPkM: 90000,
      thresholdM: thresholdM,
      soundEnabled: true,
      smsEnabled: false,
      phone: '',
      messageTemplate: 'Train arrived at {station} ({pk}) at {time}',
    );

void main() {
  group('ArrivalAlarmLogic', () {
    test('distance to station is ~0 at the station and grows away', () {
      final l = ArrivalAlarmLogic(cfg());
      expect(l.distanceToStationM(36.7, 4.0), lessThan(10));
      // ~111 m per latitude degree.
      expect(l.distanceToStationM(36.71, 4.0), inExclusiveRange(900, 1300));
    });

    test('does NOT fire when armed while already inside the zone', () {
      final l = ArrivalAlarmLogic(cfg(thresholdM: 2000));
      // 500 m north of the station (inside a 2000 m zone).
      expect(l.evaluate(lat: 36.7045, lon: 4.0), AlarmEval.inside);
      expect(l.evaluate(lat: 36.7045, lon: 4.0), AlarmEval.inside);
      expect(l.evaluate(lat: 36.7045, lon: 4.0), AlarmEval.inside);
      expect(l.fired, isFalse);
    });

    test('fires after leaving the zone then 2 in-zone fixes', () {
      final l = ArrivalAlarmLogic(cfg(thresholdM: 1000));
      // Far away (5 km) — outside sample.
      expect(l.evaluate(lat: 36.745, lon: 4.0), AlarmEval.idle);
      // 500 m north — inside but only 1 sample so far.
      expect(l.evaluate(lat: 36.7045, lon: 4.0), AlarmEval.inside);
      // Second in-zone fix -> fires.
      expect(l.evaluate(lat: 36.7045, lon: 4.0), AlarmEval.fired);
      expect(l.fired, isTrue);
      // One-shot: no further firings.
      expect(l.evaluate(lat: 36.7045, lon: 4.0), AlarmEval.idle);
    });

    test('a single noisy in-zone fix does not fire', () {
      final l = ArrivalAlarmLogic(cfg(thresholdM: 1000));
      expect(l.evaluate(lat: 36.745, lon: 4.0), AlarmEval.idle);
      expect(l.evaluate(lat: 36.7045, lon: 4.0), AlarmEval.inside);
      expect(l.evaluate(lat: 36.745, lon: 4.0), AlarmEval.idle); // back out
      expect(l.evaluate(lat: 36.7045, lon: 4.0), AlarmEval.inside); // streak reset
      expect(l.fired, isFalse);
    });

    test('null / invalid fix is idle', () {
      final l = ArrivalAlarmLogic(cfg());
      expect(l.evaluate(), AlarmEval.idle);
      expect(l.evaluate(lat: 0, lon: 0), AlarmEval.idle);
    });

    test('reset() re-arms the cycle', () {
      final l = ArrivalAlarmLogic(cfg());
      l.evaluate(lat: 36.745, lon: 4.0);
      l.evaluate(lat: 36.7045, lon: 4.0);
      l.evaluate(lat: 36.7045, lon: 4.0); // fired
      l.reset();
      expect(l.fired, isFalse);
      expect(l.outsideSeen, isFalse);
    });

    test('composeMessage replaces station, pk and time tokens', () {
      expect(
        ArrivalAlarmLogic.composeMessage(
            'وصل القطار إلى {station} ({pk}) على الساعة {time}',
            'بوسويل',
            'PK 090+000',
            '14:35'),
        'وصل القطار إلى بوسويل (PK 090+000) على الساعة 14:35',
      );
      expect(
        ArrivalAlarmLogic.composeMessage('{station}-{pk}-{time}', 'A', 'B', 'C'),
        'A-B-C',
      );
      // Unknown tokens stay untouched.
      expect(
        ArrivalAlarmLogic.composeMessage('{station} {speed}', 'A', 'B', 'C'),
        'A {speed}',
      );
    });

    test('normalizePhone accepts local and international numbers', () {
      expect(ArrivalAlarmLogic.normalizePhone('0555 12 34 56'), '0555123456');
      expect(ArrivalAlarmLogic.normalizePhone('+213-555-123-456'),
          '+213555123456');
      expect(ArrivalAlarmLogic.normalizePhone('(+213) 555 123456'),
          '+213555123456');
      // Too short / letters -> empty (invalid).
      expect(ArrivalAlarmLogic.normalizePhone('123'), '');
      expect(ArrivalAlarmLogic.normalizePhone('0555ABC123'), '');
      expect(ArrivalAlarmLogic.normalizePhone(''), '');
    });

    test('haversine sanity: 1 deg latitude ~ 111 km', () {
      final d = haversineM(36.0, 4.0, 37.0, 4.0);
      expect(d, inExclusiveRange(110000, 112500));
    });
  });
}
