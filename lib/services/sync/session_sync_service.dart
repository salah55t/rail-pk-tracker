/// Session sync service: pairing (8-char code, 12 h expiry, 5 failed joins
/// per minute), broadcast of payloads to RTDB, offline outbox flushing.
/// Everything degrades to LOCAL-ONLY when Firebase is not configured.
///
/// v1.3.1 fixes:
///  - `broadcast()` no longer trusts a TCP "online probe" (raw 1.1.1.1:53 is
///    blocked on several Algerian mobile networks -> everything silently
///    queued). It now ALWAYS attempts the PUT and enqueues on failure.
///  - Each update also refreshes `/sessions/<sid>/latest.json` so a watcher
///    bootstraps instantly (and can show staleness) without waiting for SSE.
///  - The sender's session id is persisted (`ownSessionId`) and restored on
///    app start — previously the pairing screen wrote a pairing doc but the
///    sync service kept `sessionId == ''`, so NOTHING was ever broadcast.
///  - Creating a new code deletes the previous pairing doc + session node.
library;

import 'dart:async';
import 'dart:math';

import '../outbox_queue.dart';
import '../settings_service.dart';
import 'rtdb_client.dart';

class SyncStatus {
  final bool configured;
  final bool online;
  final int queued;
  final String phase; // local_only | pairing_ready | streaming | error
  final String? lastError;

  const SyncStatus({
    required this.configured,
    required this.online,
    required this.queued,
    required this.phase,
    this.lastError,
  });
}

class PairingException implements Exception {
  final String reason;
  PairingException(this.reason);
}

class SessionSyncService {
  static const int pairingTtlHours = 12;
  static const int maxFailedJoinsPerMinute = 5;

  final RtdbClient client;
  final SettingsService settings;
  final OutboxQueue? outbox;
  final String deviceId;
  final String sessionPrefix = 'RE_GHAIa_TADJENANET';

  String sessionId = '';
  StreamController<SyncStatus>? _statusCtl;
  Timer? _flushTimer;

  SessionSyncService({
    required this.client,
    required this.settings,
    this.outbox,
    required this.deviceId,
  });

  Stream<SyncStatus> statusStream() async* {
    _statusCtl ??= StreamController<SyncStatus>.broadcast();
    yield _snapshot();
    yield* _statusCtl!.stream;
  }

  SyncStatus _snapshot() => SyncStatus(
        configured: client.configured,
        online: client.configured && sessionId.isNotEmpty,
        queued: outbox?.length ?? 0,
        phase: !client.configured
            ? 'local_only'
            : sessionId.isNotEmpty
                ? 'streaming'
                : settings.settings.pairingCode != null
                    ? 'pairing_ready'
                    : 'idle',
      );

  void _notify() {
    _statusCtl?.add(_snapshot());
  }

  /// Restores the session id persisted by a previous pairing so broadcasts
  /// resume after an app restart without re-pairing.
  void restoreSessionFromSettings() {
    final sid = settings.settings.ownSessionId;
    if (sid != null && sid.isNotEmpty) sessionId = sid;
  }

  /// Creates a fresh pairing code for this device; valid 12 h.
  Future<String> createPairingCode(String deviceName) async {
    if (!client.configured) {
      throw PairingException('sync_not_configured');
    }
    final ok = await client.signInAnonymously();
    if (!ok) throw PairingException('auth_failed');
    final oldCode = settings.settings.pairingCode;
    final oldSid = settings.settings.ownSessionId;
    final newSessionId = 's-$deviceId-${DateTime.now().millisecondsSinceEpoch}';
    final code = _generateCode();
    final now = DateTime.now().millisecondsSinceEpoch;
    final okPut = await client.put('/pairings/$code.json', {
      'sessionId': newSessionId,
      'deviceId': deviceId,
      'deviceName': deviceName,
      'corridor': sessionPrefix,
      'createdAt': now,
      'expiresAt': now + pairingTtlHours * 3600 * 1000,
      'status': 'open',
    });
    if (!okPut) throw PairingException('rtdb_write_failed');
    sessionId = newSessionId;
    await settings.update(settings.settings.copyWith(
      pairingCode: () => code,
      pairingExpiresAtMs: now + pairingTtlHours * 3600 * 1000,
      ownSessionId: () => sessionId,
    ));
    _notify();
    // Housekeeping (best effort): drop the previous pairing doc + session.
    if (oldCode != null && oldCode != code) {
      unawaited(client.delete('/pairings/$oldCode.json'));
    }
    if (oldSid != null && oldSid.isNotEmpty && oldSid != sessionId) {
      unawaited(client.delete('/sessions/$oldSid.json'));
    }
    return code;
  }

  /// Receiver side: resolve a code to the sender session id (rate limited).
  Future<String> joinByCode(String code) async {
    if (!client.configured) throw PairingException('sync_not_configured');
    _enforceJoinRateLimit();
    final ok = await client.signInAnonymously();
    if (!ok) throw PairingException('auth_failed');
    final doc = await client.get('/pairings/${code.toUpperCase()}.json');
    if (doc == null) {
      _recordFailedJoin();
      throw PairingException('code_not_found');
    }
    final expiresAt = (doc['expiresAt'] as num?)?.toInt() ?? 0;
    if (DateTime.now().millisecondsSinceEpoch > expiresAt) {
      _recordFailedJoin();
      throw PairingException('code_expired');
    }
    final sid = doc['sessionId'] as String?;
    if (sid == null || sid.isEmpty) {
      _recordFailedJoin();
      throw PairingException('code_not_found');
    }
    await settings.update(settings.settings.copyWith(
      watchingSessionId: () => sid,
    ));
    _notify();
    return sid;
  }

  final List<int> _failedJoins = [];
  void _enforceJoinRateLimit() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _failedJoins.removeWhere((t) => now - t > 60000);
    if (_failedJoins.length >= maxFailedJoinsPerMinute) {
      throw PairingException('too_many_attempts');
    }
  }

  void _recordFailedJoin() {
    _failedJoins.add(DateTime.now().millisecondsSinceEpoch);
  }

  String _generateCode() {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // no I, O, 0, 1
    final rnd = Random.secure();
    return List.generate(8, (_) => alphabet[rnd.nextInt(alphabet.length)]).join();
  }

  /// Sends one payload: PUT the sequential position + refresh the `latest`
  /// node. On ANY failure the payload goes to the outbox (flushed every 30 s)
  /// — the network itself is the connectivity probe.
  Future<bool> broadcast(Map<String, dynamic> payload) async {
    final seq = (payload['seq'] ?? 0) as int;
    if (!client.configured || sessionId.isEmpty) {
      // Nothing to send to yet (not configured / not paired): do NOT fill the
      // outbox (2000-entry cap + a Hive write every cycle for nothing).
      _notify();
      return false;
    }
    var sent = false;
    try {
      sent = await client
          .put('/sessions/$sessionId/positions/$seq.json', payload);
      if (sent) {
        // Best-effort: instant bootstrap + staleness display for watchers.
        // Not awaited strictly — but keeping it awaited avoids interleaving
        // two requests on the shared http client.
        await client.put('/sessions/$sessionId/latest.json', payload);
      }
    } catch (_) {
      sent = false;
    }
    if (!sent) await outbox?.enqueue(seq, payload);
    _notify();
    return sent;
  }

  /// Drains the outbox whenever called; returns entries sent.
  Future<int> flushOutbox() async {
    final ob = outbox;
    if (!client.configured || sessionId.isEmpty || ob == null) return 0;
    final sent = await ob.flush((seq, payload) async {
      return client.put('/sessions/$sessionId/positions/$seq.json', payload);
    });
    if (sent > 0) _notify();
    return sent;
  }

  void startFlushLoop() {
    _flushTimer?.cancel();
    _flushTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      flushOutbox().catchError((_) => 0);
    });
  }

  void stopFlushLoop() {
    _flushTimer?.cancel();
    _flushTimer = null;
  }

  void dispose() {
    stopFlushLoop();
    _statusCtl?.close();
    _statusCtl = null;
  }
}
