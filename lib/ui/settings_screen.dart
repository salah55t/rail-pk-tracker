/// Settings: broadcast interval, PK offset, language, corridor info.
library;

import 'package:flutter/material.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/providers.dart';
import '../services/settings_service.dart';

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
    await ref.read(backgroundRunnerProvider).notifySettingsChanged();
    if (mounted) Navigator.of(context).pop();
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
              ButtonSegment(value: 1, label: Text('1')),
              ButtonSegment(value: 2, label: Text('2')),
              ButtonSegment(value: 5, label: Text('5')),
              ButtonSegment(value: 10, label: Text('10')),
            ],
            selected: {current.broadcastIntervalMin},
            onSelectionChanged: (sel) async {
              await settingsSvc
                  .update(current.copyWith(broadcastIntervalMin: sel.first));
              await ref.read(backgroundRunnerProvider).notifySettingsChanged();
            },
          ),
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
          Text(l.batteryHint, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
        ],
      ),
    );
  }
}
