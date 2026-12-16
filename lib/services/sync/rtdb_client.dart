/// Firebase Realtime Database REST client with anonymous auth.
/// Uses NO firebase_* Gradle plugins, so the APK builds without a
/// google-services.json. Configuration comes from assets/firebase_config.json;
/// while it contains placeholders the client reports `configured == false`
/// and every call degrades gracefully (LOCAL-ONLY mode).
///
/// v1.3.1 sync-overhaul fixes:
///  - SSE events are NORMALIZED: RTDB REST streaming wraps every put/patch in
///    an envelope `{"path": "...", "data": ...}`. The old client surfaced the
///    envelope as-is and the watch screen silently dropped EVERY update
///    (nothing was ever displayed). Events are now
///    `{event, path, data}` with the envelope unwrapped.
///  - Multi-line `data:` SSE fields are accumulated until the blank line
///    (SSE spec) instead of parsed per-line.
///  - Idle watchdog: RTDB sends keep-alive ~every 60 s; if nothing arrives
///    for [idleTimeout] the connection is force-closed and reopened, so a
///    silently-dropped mobile-data socket can no longer freeze the watch.
///  - `keep-alive`, `cancel`, `auth_revoked`, `open`, `closed` are surfaced
///    as synthetic events so the UI can show live connection status.
///  - The anonymous refresh token is PERSISTED (SharedPreferences) and
///    restored on the next start: no new anonymous Firebase user per launch,
///    faster sign-in, fewer Identity-Toolkit rate-limit 400s.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class FirebaseConfig {
  final String apiKey;
  final String projectId;
  final String databaseUrl;
  const FirebaseConfig({required this.apiKey, required this.projectId, required this.databaseUrl});

  bool get configured =>
      apiKey.isNotEmpty &&
      !apiKey.startsWith('PLACEHOLDER') &&
      (databaseUrl.contains('firebaseio.com') ||
          databaseUrl.contains('firebasedatabase.app')) &&
      !databaseUrl.contains('PLACEHOLDER');

  static Future<FirebaseConfig> load() async {
    try {
      final raw = await rootBundle.loadString('assets/firebase_config.json');
      final j = jsonDecode(raw) as Map<String, dynamic>;
      return FirebaseConfig(
        apiKey: (j['apiKey'] ?? '') as String,
        projectId: (j['projectId'] ?? '') as String,
        databaseUrl: (j['databaseUrl'] ?? '') as String,
      );
    } catch (_) {
      return const FirebaseConfig(apiKey: '', projectId: '', databaseUrl: '');
    }
  }
}

/// Normalized stream event. [path] and [data] are meaningful for put/patch;
/// `keepalive`/`open`/`closed` carry nulls; `cancel`/`error` carry the reason
/// in [data] (or [detail] for HTTP failures).
class SyncEvent {
  final String event;
  final String? path;
  final dynamic data;
  final String? detail;
  const SyncEvent(this.event, {this.path, this.data, this.detail});

  Map<String, dynamic> toMap() =>
      {'event': event, 'path': path, 'data': data, 'detail': detail};
}

class RtdbClient {
  final FirebaseConfig cfg;
  final http.Client _http = http.Client();
  String? _idToken;
  String? _refreshToken;
  int _tokenExpiresAtMs = 0;
  bool _persistLoaded = false;

  static const _kId = 'rtdb_id_token';
  static const _kRefresh = 'rtdb_refresh_token';
  static const _kExp = 'rtdb_token_exp_ms';

  /// RTDB sends keep-alive every ~60 s; no line for this long => dead socket.
  static const idleTimeout = Duration(seconds: 75);

  RtdbClient(this.cfg);

  bool get configured => cfg.configured;

  // ---------------------------------------------------------------- auth --

  Future<bool> signInAnonymously() async {
    if (!configured) return false;
    await _loadPersistedToken();
    // Still-valid cached token -> done (no new anonymous user per launch).
    if (_idToken != null &&
        DateTime.now().millisecondsSinceEpoch < _tokenExpiresAtMs - 60000) {
      return true;
    }
    if (_refreshToken != null && await _refresh(_refreshToken!)) return true;
    return _signUpFresh();
  }

  Future<bool> _signUpFresh() async {
    try {
      final r = await _http
          .post(
            Uri.parse(
                'https://identitytoolkit.googleapis.com/v1/accounts:signUp?key=${cfg.apiKey}'),
            body: jsonEncode({'returnSecureToken': true}),
            headers: {'Content-Type': 'application/json'},
          )
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return false;
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      _applyToken(
        idToken: j['idToken'] as String?,
        refreshToken: j['refreshToken'] as String?,
        expiresS: int.tryParse('${j['expiresIn']}') ?? 3600,
      );
      return _idToken != null;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _refresh(String refreshToken) async {
    try {
      final r = await _http
          .post(
            Uri.parse(
                'https://securetoken.googleapis.com/v1/token?key=${cfg.apiKey}'),
            body: jsonEncode(
                {'grant_type': 'refresh_token', 'refresh_token': refreshToken}),
            headers: {'Content-Type': 'application/json'},
          )
          .timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return false;
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      _applyToken(
        idToken: j['id_token'] as String?,
        refreshToken: j['refresh_token'] as String?,
        expiresS: int.tryParse('${j['expires_in']}') ?? 3600,
      );
      return _idToken != null;
    } catch (_) {
      return false;
    }
  }

  void _applyToken({String? idToken, String? refreshToken, int expiresS = 3600}) {
    if (idToken == null) return;
    _idToken = idToken;
    if (refreshToken != null) _refreshToken = refreshToken;
    _tokenExpiresAtMs = DateTime.now().millisecondsSinceEpoch + expiresS * 1000;
    _persistToken();
  }

  Future<bool> _ensureToken() async {
    if (!configured) return false;
    if (_idToken != null &&
        DateTime.now().millisecondsSinceEpoch < _tokenExpiresAtMs - 60000) {
      return true;
    }
    await _loadPersistedToken();
    if (_refreshToken != null && await _refresh(_refreshToken!)) return true;
    return _signUpFresh();
  }

  Future<void> _loadPersistedToken() async {
    if (_persistLoaded) return;
    _persistLoaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      _idToken ??= p.getString(_kId);
      _refreshToken ??= p.getString(_kRefresh);
      _tokenExpiresAtMs = p.getInt(_kExp) ?? _tokenExpiresAtMs;
    } catch (_) {}
  }

  Future<void> _persistToken() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (_idToken != null) await p.setString(_kId, _idToken!);
      if (_refreshToken != null) await p.setString(_kRefresh, _refreshToken!);
      await p.setInt(_kExp, _tokenExpiresAtMs);
    } catch (_) {}
  }

  // --------------------------------------------------------------- calls --

  Uri _uri(String path) {
    // Some 2024+ RTDB projects reject `Authorization: Bearer <idToken>` and
    // `?access_token=` with 401 "Unauthorized request." while accepting the
    // ID token via the legacy `auth=` query parameter (verified against the
    // production railpk database). So we always pass the token this way and
    // drop the header entirely.
    final t = _idToken;
    final suffix = (t == null || t.isEmpty) ? '' : '?auth=$t';
    return Uri.parse('${cfg.databaseUrl}$path$suffix');
  }

  /// PUT (replace) a JSON value at [path], e.g. "/sessions/s1/latest.json".
  Future<bool> put(String path, Object? value) async {
    if (!await _ensureToken()) return false;
    try {
      final r = await _http
          .put(
            _uri(path),
            body: jsonEncode(value),
            headers: {'Content-Type': 'application/json'},
          )
          .timeout(const Duration(seconds: 15));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// DELETE the node at [path] (housekeeping of expired pairings/sessions).
  Future<bool> delete(String path) async {
    if (!await _ensureToken()) return false;
    try {
      final r =
          await _http.delete(_uri(path)).timeout(const Duration(seconds: 15));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> get(String path) async {
    if (!await _ensureToken()) return null;
    try {
      final r =
          await _http.get(_uri(path)).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return null;
      return jsonDecode(r.body) as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------- stream ----

  /// Normalized SSE subscription to [path]. Reconnects forever with backoff.
  /// Synthetic events: `open`, `closed`, `keepalive`, `cancel`, `error`,
  /// `not_configured` (see [SyncEvent]).
  Stream<SyncEvent> stream(String path) async* {
    var backoff = const Duration(seconds: 2);
    const maxBackoff = Duration(minutes: 1);
    while (true) {
      if (!await _ensureToken()) {
        yield const SyncEvent('not_configured',
            detail: 'auth_or_config_failed');
        await Future.delayed(const Duration(seconds: 10));
        continue;
      }
      StreamSubscription<String>? sub;
      StreamController<SyncEvent>? ctrl;
      Timer? idle;
      try {
        final req = http.Request('GET', _uri(path))
          ..headers['Accept'] = 'text/event-stream';
        final res = await _http.send(req).timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) {
          yield SyncEvent('error', detail: 'http_${res.statusCode}');
          await Future.delayed(backoff);
          backoff *= 2;
          if (backoff > maxBackoff) backoff = maxBackoff;
          continue;
        }
        backoff = const Duration(seconds: 2);
        ctrl = StreamController<SyncEvent>();
        var lastLineMs = DateTime.now().millisecondsSinceEpoch;
        final parser = _SseParser();
        yield const SyncEvent('open');

        void dispatch(SyncEvent? ev) {
          if (ev == null || ctrl == null || ctrl.isClosed) return;
          if (ev.event == 'auth_revoked') {
            // Token revoked: drop the connection so the loop re-auths with a
            // refreshed ID token immediately instead of hanging silently.
            _tokenExpiresAtMs = 0;
            sub?.cancel();
            if (!ctrl.isClosed) ctrl.close();
            return;
          }
          ctrl.add(ev);
          // RTDB told us this path is off-limits: reconnecting only helps
          // after rules change, so keep the loop but through the backoff.
          if (ev.event == 'cancel') {
            sub?.cancel();
            if (!ctrl.isClosed) ctrl.close();
          }
        }

        sub = res.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(
          (line) {
            lastLineMs = DateTime.now().millisecondsSinceEpoch;
            dispatch(parser.feed(line));
          },
          onDone: () {
            dispatch(parser.flush());
            if (ctrl != null && !ctrl.isClosed) ctrl.close();
          },
          onError: (Object e) {
            dispatch(SyncEvent('error', detail: '$e'));
            if (ctrl != null && !ctrl.isClosed) ctrl.close();
          },
        );

        idle = Timer.periodic(const Duration(seconds: 5), (_) {
          final idleFor =
              DateTime.now().millisecondsSinceEpoch - lastLineMs;
          if (idleFor > idleTimeout.inMilliseconds) {
            // Force-close a silently dead socket; the loop below reconnects.
            sub?.cancel();
            if (ctrl != null && !ctrl.isClosed) ctrl.close();
          }
        });

        yield* ctrl.stream;
      } catch (e) {
        yield SyncEvent('error', detail: '$e');
        await Future.delayed(backoff);
        backoff *= 2;
        if (backoff > maxBackoff) backoff = maxBackoff;
        continue;
      } finally {
        idle?.cancel();
        try {
          await sub?.cancel();
        } catch (_) {}
        if (ctrl != null && !ctrl.isClosed) {
          try {
            await ctrl.close();
          } catch (_) {}
        }
      }
      yield const SyncEvent('closed');
      await Future.delayed(backoff);
    }
  }

  void dispose() => _http.close();
}

/// Incremental SSE parser: accumulates `event:`/`data:` lines and emits one
/// normalized [SyncEvent] per blank line (per the SSE spec a record may span
/// several `data:` lines).
class _SseParser {
  String? _event;
  final StringBuffer _data = StringBuffer();

  SyncEvent? feed(String line) {
    if (line.startsWith('event:')) {
      _event = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      if (_data.isNotEmpty) _data.write('\n');
      _data.write(line.substring(5).trimLeft());
    } else if (line.isEmpty) {
      return flush();
    }
    return null;
  }

  SyncEvent? flush() {
    final ev = _event;
    final raw = _data.toString();
    _event = null;
    _data.clear();
    if (ev == null || ev.isEmpty) return null;
    if (ev == 'keep-alive') {
      return const SyncEvent('keepalive');
    }
    dynamic parsed;
    if (raw.isNotEmpty && raw != 'null') {
      try {
        parsed = jsonDecode(raw);
      } catch (_) {
        parsed = raw;
      }
    }
    if (ev == 'put' || ev == 'patch') {
      // RTDB envelope: {"path": "/x", "data": <value or null>}
      if (parsed is Map) {
        return SyncEvent(ev,
            path: parsed['path']?.toString(), data: parsed['data']);
      }
      return SyncEvent(ev, path: null, data: parsed);
    }
    // cancel / auth_revoked / anything else
    return SyncEvent(ev, data: parsed);
  }
}
