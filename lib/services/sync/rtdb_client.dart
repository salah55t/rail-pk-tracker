/// Firebase Realtime Database REST client with anonymous auth.
/// Uses NO firebase_* Gradle plugins, so the APK builds without a
/// google-services.json. Configuration comes from assets/firebase_config.json;
/// while it contains placeholders the client reports `configured == false`
/// and every call degrades gracefully (LOCAL-ONLY mode).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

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

class RtdbClient {
  final FirebaseConfig cfg;
  final http.Client _http = http.Client();
  String? _idToken;
  String? _refreshToken;
  int _tokenExpiresAtMs = 0;

  RtdbClient(this.cfg);

  bool get configured => cfg.configured;

  /// Anonymous sign-in via Identity Toolkit REST.
  Future<bool> signInAnonymously() async {
    if (!configured) return false;
    try {
      final r = await _http.post(
        Uri.parse('https://identitytoolkit.googleapis.com/v1/accounts:signUp?key=${cfg.apiKey}'),
        body: jsonEncode({'returnSecureToken': true}),
        headers: {'Content-Type': 'application/json'},
      );
      if (r.statusCode != 200) return false;
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      _idToken = j['idToken'] as String?;
      _refreshToken = j['refreshToken'] as String?;
      _tokenExpiresAtMs = DateTime.now().millisecondsSinceEpoch +
          (int.tryParse('${j['expiresIn']}') ?? 3600) * 1000;
      return _idToken != null;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _ensureToken() async {
    if (!configured) return false;
    if (_idToken != null &&
        DateTime.now().millisecondsSinceEpoch < _tokenExpiresAtMs - 60000) {
      return true;
    }
    if (_refreshToken != null) {
      try {
        final r = await _http.post(
          Uri.parse('https://securetoken.googleapis.com/v1/token?key=${cfg.apiKey}'),
          body: jsonEncode({'grant_type': 'refresh_token', 'refresh_token': _refreshToken}),
          headers: {'Content-Type': 'application/json'},
        );
        if (r.statusCode == 200) {
          final j = jsonDecode(r.body) as Map<String, dynamic>;
          _idToken = j['id_token'] as String?;
          _refreshToken = j['refresh_token'] as String?;
          _tokenExpiresAtMs = DateTime.now().millisecondsSinceEpoch +
              (int.tryParse('${j['expires_in']}') ?? 3600) * 1000;
          return _idToken != null;
        }
      } catch (_) {}
    }
    return signInAnonymously();
  }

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

  /// PUT (replace) a JSON value at [path], e.g. "/sessions/s1/positions/42.json".
  Future<bool> put(String path, Object? value) async {
    if (!await _ensureToken()) return false;
    try {
      final r = await _http.put(
        _uri(path),
        body: jsonEncode(value),
        headers: {'Content-Type': 'application/json'},
      ).timeout(const Duration(seconds: 15));
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> get(String path) async {
    if (!await _ensureToken()) return null;
    try {
      final r = await _http.get(_uri(path)).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) return null;
      return jsonDecode(r.body) as Map<String, dynamic>?;
    } catch (_) {
      return null;
    }
  }

  /// SSE subscription to [path] (RTDB REST streaming). Reconnects with backoff.
  Stream<Map<String, dynamic>> stream(String path) async* {
    var backoff = const Duration(seconds: 2);
    while (true) {
      if (!await _ensureToken()) {
        yield {'event': 'error', 'data': 'not_configured'};
        await Future.delayed(const Duration(seconds: 10));
        continue;
      }
      try {
        final req = http.Request('GET', _uri(path))
          ..headers['Accept'] = 'text/event-stream';
        final res = await _http.send(req).timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) {
          await Future.delayed(backoff);
          backoff *= 2;
          continue;
        }
        backoff = const Duration(seconds: 2);
        await for (final chunk in res.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
          if (chunk.startsWith('event: ')) {
            _sseEvent = chunk.substring(7).trim();
          } else if (chunk.startsWith('data: ') && _sseEvent != null && _sseEvent != 'keep-alive') {
            final d = jsonDecode(chunk.substring(6)) as Map<String, dynamic>;
            yield {'event': _sseEvent!, 'data': d};
          } else if (chunk.isEmpty) {
            _sseEvent = null;
          }
        }
      } catch (_) {
        await Future.delayed(backoff);
        backoff = backoff * 2 > const Duration(minutes: 1) ? const Duration(minutes: 1) : backoff * 2;
      }
    }
  }

  String? _sseEvent;

  void dispose() => _http.close();
}
