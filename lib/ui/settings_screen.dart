// ignore_for_file: deprecated_member_use

/// Settings: broadcast interval, PK offset, language, corridor info.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/providers.dart';
import '../services/settings_service.dart';
import '../services/tracking_service_control.dart';
import 'liquid_glass.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  late TextEditingController _offsetCtl;

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsServiceProvider).settings;
    _offsetCtl =
        TextEditingController(text: s.pkOffsetM == 0 ? '' : s.pkOffsetM.toStringAsFixed(0));
  }

  @override
  void dispose() {
    _offsetCtl.dispose();
    super.dispose();
  }

  Future<void> _save(AppSettings current) async {
    final offset = double.tryParse(_offsetCtl.text.replaceAll(' ', '')) ?? 0;
    await ref.read(settingsServiceProvider).update(
          current.copyWith(pkOffsetM: offset),
        );
    await ref.read(trackingControllerProvider).notifySettingsChanged();
    if (mounted) Navigator.of(context).pop();
  }

  /// Shows the on-device diagnostics log (native crashes, service failures,
  /// tracking start steps) so a device-side problem can be reported without
  /// adb. Every step is guarded.
  Future<void> _showLog() async {
    final l = AppLocalizations.of(context)!;
    final log = await TrackingServiceControl.readLog();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF101010),
        title: Text(l.errorLog),
        content: SizedBox(
          width: 320,
          height: 260,
          child: SingleChildScrollView(
            child: SelectableText(
              log.isEmpty ? l.logEmpty : log,
              style: const TextStyle(
                  fontFamily: 'monospace', fontSize: 11, color: Colors.greenAccent),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              if (log.isEmpty) return;
              try {
                await Clipboard.setData(ClipboardData(text: log));
                if (mounted && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(l.copiedToClipboard)));
                }
              } catch (_) {}
            },
            child: Text(l.copyLog),
          ),
          TextButton(
            onPressed: () async {
              await TrackingServiceControl.clearLog();
              if (mounted) Navigator.of(context).pop();
            },
            child: Text(l.clearLog),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l.ok),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final settingsSvc = ref.watch(settingsServiceProvider);
    final current = settingsSvc.settings;
    final corridorAsync = ref.watch(corridorProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(l.settings),
        actions: [
          TextButton(
            onPressed: () => _save(current),
            child: Text(l.save),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(l.broadcastInterval, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 20, label: Text('20 s')),
              ButtonSegment(value: 60, label: Text('1 m')),
              ButtonSegment(value: 300, label: Text('5 m')),
              ButtonSegment(value: 600, label: Text('10 m')),
            ],
            selected: {current.broadcastIntervalSec},
            onSelectionChanged: (sel) async {
              await settingsSvc
                  .update(current.copyWith(broadcastIntervalSec: sel.first));
              await ref.read(trackingControllerProvider).notifySettingsChanged();
            },
          ),
          const SizedBox(height: 8),
          Text(l.updateEverySeconds(current.broadcastIntervalSec),
              style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
          const SizedBox(height: 20),
          Text(l.pkOffset, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: _offsetCtl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              hintText: '0',
            ),
          ),
          const SizedBox(height: 20),
          Text(l.language, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'ar', label: Text('العربية')),
              ButtonSegment(value: 'fr', label: Text('Français')),
              ButtonSegment(value: 'en', label: Text('English')),
            ],
            selected: {current.languageCode},
            onSelectionChanged: (sel) async {
              await settingsSvc.update(current.copyWith(languageCode: sel.first));
            },
          ),
          const SizedBox(height: 24),
          // v1.4.7: liquid-glass FX toggle (weak-GPU rescue / battery). The
          // switch applies LIVE: every glass widget reads LiquidGlassFX
          // at build, so the corridor screen re-renders without frost.
          Text(l.glassEffects, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
              child: Text(l.glassEffectsHint,
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
            ),
            Switch(
              value: current.glassEffects,
              onChanged: (v) {
                LiquidGlassFX.enabled = v;
                settingsSvc.update(current.copyWith(glassEffects: v));
              },
            ),
          ]),
          const SizedBox(height: 24),
          Text(l.corridorInfo, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          corridorAsync.when(
            loading: () => const SizedBox.shrink(),
            error: (e, _) => Text('ERROR: $e'),
            data: (c) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.corridorLength((c.lengthM / 1000).toStringAsFixed(1))),
                Text(l.stationCount(c.stations.length)),
                Text('Source: ${c.source} (${c.generatedAtUtc})'),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Text(l.errorLog, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.bug_report, size: 18),
            label: Text(l.viewLog),
            onPressed: _showLog,
          ),
          const SizedBox(height: 24),
          Text(l.batteryHint, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
        ],
      ),
    );
  }
}
