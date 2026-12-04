// ignore_for_file: deprecated_member_use

/// Pairing screen: generate an 8-char sender code (12 h TTL) or enter a code
/// to watch the remote train. Requires Firebase config; otherwise shows the
/// LOCAL-ONLY banner.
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
  String? _message;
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

  Future<void> _generateCode() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      final deviceId = prefs.getString('device_id') ?? 'dev-unknown';
      final code = _newCode();
      final sessionId = 's-$deviceId-${DateTime.now().millisecondsSinceEpoch}';
      final now = DateTime.now().millisecondsSinceEpoch;
      final ok = await _client!.signInAnonymously() &&
          await _client!.put('/pairings/$code.json', {
            'sessionId': sessionId,
            'deviceId': deviceId,
            'corridor': 'RE_GHAIa_TADJENANET',
            'createdAt': now,
            'expiresAt': now + 12 * 3600 * 1000,
            'status': 'open',
          });
      if (!ok) {
        setState(() {
          _busy = false;
          _message = 'auth_failed';
        });
        return;
      }
      await prefs.setString('pairing_code', code);
      await prefs.setInt('pairing_expires_ms', now + 12 * 3600 * 1000);
      await prefs.setString('current_session_id', sessionId);
      final svc = ref.read(settingsServiceProvider);
      await svc.update(svc.settings.copyWith(
        pairingCode: () => code,
        pairingExpiresAtMs: now + 12 * 3600 * 1000,
      ));
      await ref.read(trackingControllerProvider).notifySettingsChanged();
      setState(() {
        _busy = false;
        _expiresAt = now + 12 * 3600 * 1000;
      });
    } catch (e) {
      setState(() {
        _busy = false;
        _message = '$e';
      });
    }
  }

  String _newCode() {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final now = DateTime.now().microsecondsSinceEpoch;
    var seed = now ^ (now >> 13);
    return List.generate(8, (i) {
      seed = (seed * 6364136223846793005 + 1442695040888963407) & 0x7FFFFFFFFFFFFFFF;
      return alphabet[(seed >> (i + 8)) % alphabet.length];
    }).join();
  }

  Future<void> _join() async {
    final code = _codeCtl.text.trim().toUpperCase();
    if (code.length != 8) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final sid = await _watcherSessionId(code);
      if (sid == null) {
        setState(() {
          _busy = false;
          _message = 'code_not_found';
        });
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('watching_session_id', sid);
      setState(() => _busy = false);
      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => WatchScreen(sessionId: sid)),
      );
    } catch (e) {
      setState(() {
        _busy = false;
        _message = '$e';
      });
    }
  }

  Future<String?> _watcherSessionId(String code) async {
    final ok = await _client!.signInAnonymously();
    if (!ok) return null;
    final doc = await _client!.get('/pairings/$code.json');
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
