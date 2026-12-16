// ignore_for_file: deprecated_member_use

/// Pairing screen: generate an 8-char sender code with a user-chosen
/// validity (v1.3.7: 12 h / 24 h / 48 h / 72 h / 7 d), revoke it (cancels
/// the pairing on the server) or enter a code to watch the remote train.
/// Requires Firebase config; otherwise shows the LOCAL-ONLY banner.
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
import 'corridor_painter.dart';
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

  /// Chosen code validity in hours (v1.3.7). Persisted as
  /// `pairingTtlHours` so the picker reopens on the same choice.
  static const _ttlChoices = [12, 24, 48, 72, 168];
  int _ttlHours = 12;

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
      final savedTtl = prefs.getInt('pairing_ttl_hours') ?? 12;
      _ttlHours = _ttlChoices.contains(savedTtl) ? savedTtl : 12;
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
      // Remember the chosen validity, then generate with it.
      final ssvc = ref.read(settingsServiceProvider);
      await ssvc.update(ssvc.settings.copyWith(pairingTtlHours: _ttlHours));
      final err = await ref
          .read(trackingControllerProvider)
          .createPairingCode(deviceId, ttlHours: _ttlHours);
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

  /// v1.3.7: revoke the current pairing after an explicit confirmation.
  /// Deletes the pairing doc + session on the server and clears the local
  /// state; the watcher side stops receiving updates immediately.
  Future<void> _cancelCode() async {
    final l = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(l.cancelCode),
        content: Text(l.cancelCodeConfirm),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.cancel)),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: CorridorPainter.neonRed),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.cancelCode)),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final err = await ref.read(trackingControllerProvider).cancelPairing();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = err == null ? l.codeCancelled : l.revokeFailed(err);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = l.revokeFailed('$e');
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

  /// Human-friendly remaining time: "2d 5h", "23h 59m" or "58m".
  String _fmtRemaining(int ms) {
    if (ms <= 0) return '0m';
    final m = ms ~/ 60000;
    final d = m ~/ 1440;
    final h = (m % 1440) ~/ 60;
    final mm = m % 60;
    if (d > 0) return h > 0 ? '${d}d ${h}h' : '${d}d';
    if (h > 0) return mm > 0 ? '${h}h ${mm}m' : '${h}h';
    return '${mm}m';
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final settingsSvc = ref.watch(settingsServiceProvider);
    final code = settingsSvc.settings.pairingCode;
    final configured = _cfg?.configured ?? false;
    final remainingMs = _expiresAt - DateTime.now().millisecondsSinceEpoch;
    final remainingMin = (remainingMs / 60000).round();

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
            Center(child: Text(_fmtRemaining(remainingMs),
                style: TextStyle(color: Colors.grey.shade700))),
          const SizedBox(height: 12),
          Text(l.codeValidity, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final ttl in _ttlChoices)
                ChoiceChip(
                  label: Text(ttl >= 24 && ttl % 24 == 0 && ttl > 24
                      ? l.ttlDays(ttl ~/ 24)
                      : l.ttlHours(ttl)),
                  selected: _ttlHours == ttl,
                  onSelected: _busy
                      ? null
                      : (sel) => setState(() => _ttlHours = sel ? ttl : _ttlHours),
                ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            icon: _busy ? const SizedBox.shrink() : const Icon(Icons.qr_code_2),
            label: Text(l.generateCode),
            onPressed: (!configured || _busy) ? null : _generateCode,
          ),
          if (code != null) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: _busy
                  ? const SizedBox.shrink()
                  : const Icon(Icons.cancel_outlined),
              label: Text(l.cancelCode),
              style: OutlinedButton.styleFrom(
                foregroundColor: CorridorPainter.neonRed,
                side: const BorderSide(color: CorridorPainter.neonRed),
              ),
              onPressed: (!configured || _busy) ? null : _cancelCode,
            ),
          ],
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
