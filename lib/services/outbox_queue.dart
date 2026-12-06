/// Offline outbox: Hive-backed FIFO keyed by `<deviceId>:<seq>`, so every
/// broadcast is idempotent on the receiver side (same seq overwrites the same
/// RTDB path). Queue is capped (oldest dropped) to bound memory.
library;

import 'dart:convert';

import 'package:hive/hive.dart';

class OutboxQueue {
  static const int kMaxEntries = 2000;
  static const String kBoxName = 'outbox';

  final Box<String> _box;
  final String Function() _deviceId;

  OutboxQueue(this._box, this._deviceId);

  static Future<OutboxQueue> open(String Function() deviceId) async {
    final box = await Hive.openBox<String>(kBoxName);
    return OutboxQueue(box, deviceId);
  }

  String keyOf(int seq) => '${_deviceId()}:$seq';

  Future<void> enqueue(int seq, Map<String, dynamic> payload) async {
    await _box.put(keyOf(seq), jsonEncode(payload));
    await _enforceCap();
  }

  /// Enforces the cap by dropping the LOWEST seq entries first.
  Future<void> _enforceCap() async {
    final keys = _sortedKeys();
    var overflow = keys.length - kMaxEntries;
    while (overflow > 0) {
      await _box.delete(keyOf(keys.first));
      keys.removeAt(0);
      overflow--;
    }
  }

  List<int> _sortedKeys() {
    final prefix = '${_deviceId()}:';
    final seqs = <int>[];
    for (final k in _box.keys) {
      final s = k.toString();
      // Only keys of THIS device; never throws on malformed/foreign keys.
      if (!s.startsWith(prefix)) continue;
      final seq = int.tryParse(s.substring(prefix.length));
      if (seq != null) seqs.add(seq);
    }
    seqs.sort();
    return seqs;
  }

  int get length => _box.length;

  /// Drains the queue in seq order. [send] must be idempotent per seq.
  /// Stops at the first failure to preserve order; returns the number sent.
  Future<int> flush(Future<bool> Function(int seq, Map<String, dynamic> payload) send) async {
    var sent = 0;
    for (final seq in _sortedKeys()) {
      final raw = _box.get(keyOf(seq));
      if (raw == null) continue;
      bool ok;
      try {
        ok = await send(seq, jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        ok = false;
      }
      if (!ok) break;
      await _box.delete(keyOf(seq));
      sent++;
    }
    return sent;
  }

  /// Drops everything (used after a pairing reset).
  Future<void> clear() => _box.clear();
}
