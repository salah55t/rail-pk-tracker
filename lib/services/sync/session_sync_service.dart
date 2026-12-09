/// Session sync service: pairing (8-char code, configurable expiry —
/// v1.3.7 offers 12 h / 24 h / 48 h / 72 h / 7 d, 5 failed joins per minute),
/// broadcast of payloads to RTDB, offline outbox flushing, and explicit
/// pairing revocation (v1.3.7 cancel button).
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
  /// Default code validity kept for backward compatibility (callers that do
  /// not pass an explicit TTL). The pairing screen lets the user pick
  /// 12 h / 24 h / 48 h / 72 h / 7 d before generating.
  static const int defaultPairingTtlHours = 12;

  /// Sanity clamp for user-chosen TTLs: 1 h .. 14 d.
  static const int minPairingTtlHours = 1;
  static const int maxPairingTtlHours = 336;

  static const int maxFailedJoinsPerMinute = 5;

  final RtdbClient client;
  final SettingsService settings;
  final OutboxQueue? outbox;
  final String deviceId;
  final String sessionPrefix = 'RE_GHAIa_TADJENANET';

  String sessionId = '';

  /// Set by cancelPairing: a revoked pairing must never be restored or
  /// broadcast again (restoreSessionFromSettings() guards on it).
  bool syncStopped = false;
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
  /// resume after an app restart without re-pairing. A revoked pairing never
  /// restores (settings were cleared + [syncStopped] guard).
  void restoreSessionFromSettings() {
    if (syncStopped) return;
    final sid = settings.settings.ownSessionId;
    if (sid != null && sid.isNotEmpty) sessionId = sid;
  }

  /// Creates a fresh pairing code for this device, valid [ttlHours] hours
  /// (clamped to 1..336; defaults to 12 h for older callers).
  Future<String> createPairingCode(String deviceName,
      {int ttlHours = defaultPairingTtlHours}) async {
    if (!client.configured) {
      throw PairingException('sync_not_configured');
    }
    final ttl = ttlHours.clamp(minPairingTtlHours, maxPairingTtlHours);
    final ok = await client.signInAnonymously();
    if (!ok) throw PairingException('auth_failed');
    final oldCode = settings.settings.pairingCode;
    final oldSid = settings.settings.ownSessionId;
    final newSessionId = 's-$deviceId-${DateTime.now().millisecondsSinceEpoch}';
    final code = _generateCode();
    final now = DateTime.now().millisecondsSinceEpoch;
    final expiresAt = now + ttl * 3600 * 1000;
    final okPut = await client.put('/pairings/$code.json', {
      'sessionId': newSessionId,
      'deviceId': deviceId,
      'deviceName': deviceName,
      'corridor': sessionPrefix,
      'createdAt': now,
      'expiresAt': expiresAt,
      'status': 'open',
    });
    if (!okPut) throw PairingException('rtdb_write_failed');
    sessionId = newSessionId;
    await settings.update(settings.settings.copyWith(
      pairingCode: () => code,
      pairingExpiresAtMs: expiresAt,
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

  /// v1.3.7: revokes the current pairing — deletes the pairing doc AND the
  /// session node on the server (watchers holding the code immediately lose
  /// access and `latest` stops updating), clears all persisted pairing state
  /// and stops broadcasting. Server cleanup is best-effort: even when the
  /// network call fails the LOCAL state is always cleared so nothing new is
  /// ever broadcast under the revoked session.
  Future<void> cancelPairing() async {
    final oldCode = settings.settings.pairingCode;
    final oldSid = settings.settings.ownSessionId;
    if (oldCode != null && oldCode.isNotEmpty) {
      try {
        await client.delete('/pairings/$oldCode.json');
      } catch (_) {}
    }
    if (oldSid != null && oldSid.isNotEmpty) {
      try {
        await client.delete('/sessions/$oldSid.json');
      } catch (_) {}
    }
    sessionId = '';
    // Belt-and-braces: a later restoreSessionFromSettings() must never
    // resurrect a revoked session.
    syncStopped = true;
    await settings.update(settings.settings.copyWith(
      pairingCode: () => null,
      ownSessionId: () => null,
    ));
    stopFlushLoop();
    _notify();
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
