// ignore_for_file: deprecated_member_use

/// Pairing screen: generate an 8-char sender code (12 h TTL) or enter a code
/// to watch the remote train. Requires Firebase config; otherwise shows the
/// LOCAL-ONLY banner.
///
/// v1.3.1 fix: code generation goes through the SHARED SessionSyncService
/// (trackingControllerProvider.createPairingCode) instead of duplicating the
/// flow locally. Previously the duplicated flow never told the tracking
/// controller which session to broadcast to, so the sender silently queued
/// every position in the outbox and nothing ever reached Firebase.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../providers/providers.dart';
import '../services/sync/rtdb_client.dart';
import 'watch_screen.dart';

class PairingScreen extends ConsumerStatefulWidget {
  const PairingScreen({super.key});

  @override
  ConsumerState<PairingScreen> createState() => _PairingScreenState();
}

class _PairingScreenState extends ConsumerState<PairingScreen> {
  FirebaseConfig? _cfg;
  RtdbClient? _client;
  final _codeCtl = TextEditingController();
  bool _busy = false;
  String? _message; // localized error text (or raw reason)
  Timer? _countdown;
  int _expiresAt = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cfg = await FirebaseConfig.load();
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _cfg = cfg;
      if (cfg.configured) _client = RtdbClient(cfg);
      _expiresAt = prefs.getInt('pairing_expires_ms') ?? 0;
    });
    _countdown = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _countdown?.cancel();
    _codeCtl.dispose();
    _client?.dispose();
    super.dispose();
  }

  String _errorText(AppLocalizations l, String reason) {
    switch (reason) {
      case 'sync_not_configured':
        return l.errSyncNotConfigured;
      case 'auth_failed':
        return l.errAuthFailed;
      case 'rtdb_write_failed':
        return l.errRtdbWrite;
      case 'code_not_found':
        return l.errCodeNotFound;
      case 'code_expired':
        return l.errCodeExpired;
      case 'too_many_attempts':
        return l.errTooManyAttempts;
      case 'network_error':
        return l.errNetwork;
      default:
        return reason;
    }
  }

  Future<void> _generateCode() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final deviceId = prefs.getString('device_id') ?? 'dev-unknown';
      final l = AppLocalizations.of(context);
      final err = await ref
          .read(trackingControllerProvider)
          .createPairingCode(deviceId);
      if (!mounted) return;
      if (err != null) {
        setState(() {
          _busy = false;
          _message = l != null ? _errorText(l, err) : err;
        });
        return;
      }
      // Countdown + displayed code: reload the provider's settings service
      // (the controller writes through its own instance on the same prefs).
      await ref.read(settingsServiceProvider).load();
      if (!mounted) return;
      _expiresAt = prefs.getInt('pairing_expires_ms') ?? 0;
      setState(() => _busy = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = '$e';
      });
    }
  }

  Future<void> _join() async {
    final code = _codeCtl.text.trim().toUpperCase();
    if (code.length != 8) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final l = AppLocalizations.of(context);
      final sid = await _watcherSessionId(code);
      if (sid == null || sid.isEmpty) {
        if (!mounted) return;
        setState(() {
          _busy = false;
          _message = l != null ? l.errCodeNotFound : 'code_not_found';
        });
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('watching_session_id', sid);
      if (!mounted) return;
      setState(() => _busy = false);
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => WatchScreen(sessionId: sid)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = '$e';
      });
    }
  }

  Future<String?> _watcherSessionId(String code) async {
    final client = _client;
    if (client == null) return null;
    final ok = await client.signInAnonymously();
    if (!ok) throw Exception('auth_failed');
    final doc = await client.get('/pairings/$code.json');
    if (doc == null) return null;
    final expiresAt = (doc['expiresAt'] ?? 0) as int;
    if (DateTime.now().millisecondsSinceEpoch > expiresAt) return null;
    return doc['sessionId'] as String?;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final settingsSvc = ref.watch(settingsServiceProvider);
    final code = settingsSvc.settings.pairingCode;
    final configured = _cfg?.configured ?? false;
    final remainingMin = ((_expiresAt - DateTime.now().millisecondsSinceEpoch) / 60000).round();

    return Scaffold(
      appBar: AppBar(title: Text(l.pairing)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!configured) ...[
            Card(
              color: Colors.orange.shade100,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(l.syncDisabled),
              ),
            ),
            const SizedBox(height: 16),
          ],
          Text(l.yourCode, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Center(
            child: Text(
              code ?? '- - - - - - - -',
              style: const TextStyle(fontSize: 34, fontFamily: 'monospace',
                  letterSpacing: 6, fontWeight: FontWeight.bold),
            ),
          ),
          if (code != null && remainingMin > 0)
            Center(child: Text('$remainingMin min',
                style: TextStyle(color: Colors.grey.shade700))),
          const SizedBox(height: 8),
          FilledButton.icon(
            icon: _busy ? const SizedBox.shrink() : const Icon(Icons.qr_code_2),
            label: Text(l.generateCode),
            onPressed: (!configured || _busy) ? null : _generateCode,
          ),
          const Divider(height: 40),
          Text(l.enterCode, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: _codeCtl,
            maxLength: 8,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              counterText: '',
              hintText: 'ABCD2345',
            ),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.visibility),
            label: Text(l.watch),
            onPressed: (!configured || _busy) ? null : _join,
          ),
          if (_message != null) ...[
            const SizedBox(height: 16),
            Text(_message!, style: const TextStyle(color: Colors.red)),
          ],
        ],
      ),
    );
  }
}
