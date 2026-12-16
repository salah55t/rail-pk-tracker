import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

import 'package:rail_pk_tracker/services/outbox_queue.dart';

void main() {
  late Directory tmp;
  late OutboxQueue q;
  var deviceId = 'devtest';

  setUpAll(() async {
    Hive.init('/tmp/hive_test_outbox_${DateTime.now().millisecondsSinceEpoch}');
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp();
    Hive.init(tmp.path);
    final box = await Hive.openBox<String>('outbox');
    await box.clear();
    q = OutboxQueue(box, () => deviceId);
  });

  tearDown(() async {
    await Hive.deleteBoxFromDisk('outbox');
    await tmp.delete(recursive: true);
  });

  test('enqueue + full flush in seq order', () async {
    final sentSeqs = <int>[];
    for (var i = 1; i <= 5; i++) {
      await q.enqueue(i, {'seq': i, 'p': 'x$i'});
    }
    expect(q.length, 5);
    final sent = await q.flush((seq, payload) async {
      sentSeqs.add(seq);
      expect(payload['seq'], seq);
      return true;
    });
    expect(sent, 5);
    expect(sentSeqs, [1, 2, 3, 4, 5]);
    expect(q.length, 0);
  });

  test('flush stops at first failure and preserves order', () async {
    for (var i = 1; i <= 5; i++) {
      await q.enqueue(i, {'seq': i});
    }
    final sent = await q.flush((seq, payload) async => seq < 3);
    expect(sent, 2);
    expect(q.length, 3);
    final remaining = <int>[];
    await q.flush((seq, payload) async {
      remaining.add(seq);
      return true;
    });
    expect(remaining, [3, 4, 5]);
  });

  test('same seq key overwrites (idempotency)', () async {
    await q.enqueue(7, {'seq': 7, 'v': 1});
    await q.enqueue(7, {'seq': 7, 'v': 2});
    expect(q.length, 1);
    await q.flush((seq, payload) async {
      expect(payload['v'], 2);
      return true;
    });
    expect(q.length, 0);
  });

  test('cap at 2000 drops the oldest seqs', () async {
    for (var i = 1; i <= 2005; i++) {
      await q.enqueue(i, {'seq': i});
    }
    expect(q.length, OutboxQueue.kMaxEntries);
    final sent = await q.flush((seq, payload) async {
      expect(seq, greaterThan(5), reason: 'oldest seqs must have been dropped');
      return true;
    });
    expect(sent, 2000);
  });

  test('deviceId change does not read old keys', () async {
    await q.enqueue(1, {'seq': 1});
    deviceId = 'devtest2';
    expect(q.length, 1); // box still has the old entry
    final sent = await q.flush((seq, payload) async => true);
    // new deviceId prefix -> the old key is not part of the new queue view
    expect(sent, 0);
  });
}
