// ignore_for_file: deprecated_member_use

/// Watch mode: live view of the remote (sender) train via RTDB SSE stream,
/// rendered on the same black neon-corridor view (no tiles, no network for
/// the map itself).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/corridor.dart';
import '../providers/providers.dart';
import '../services/sync/rtdb_client.dart';
import 'corridor_painter.dart';
import 'zoomable_corridor.dart';

class WatchScreen extends ConsumerStatefulWidget {
  final String sessionId;
  const WatchScreen({super.key, required this.sessionId});

  @override
  ConsumerState<WatchScreen> createState() => _WatchScreenState();
}

class _WatchScreenState extends ConsumerState<WatchScreen> {
  RtdbClient? _client;
  StreamSubscription<Map<String, dynamic>>? _sub;
  Map<int, Map<String, dynamic>> _positions = {};

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final cfg = await FirebaseConfig.load();
    if (!cfg.configured) return;
    _client = RtdbClient(cfg);
    await _client!.signInAnonymously();
    final sub = _client!.stream('/sessions/${widget.sessionId}/positions.json');
    _sub = sub.listen(_onEvent, onError: (_) {});
  }

  void _onEvent(Map<String, dynamic> e) {
    final event = e['event'];
    final data = e['data'];
    if (data == null) return;
    if (event == 'put' && data is Map) {
      // initial snapshot: {seq: payload, ...}
      final pos = <int, Map<String, dynamic>>{};
      data.forEach((k, v) {
        final seq = int.tryParse('$k');
        if (seq != null && v is Map) pos[seq] = Map<String, dynamic>.from(v);
      });
      if (mounted) setState(() => _positions = pos);
    } else if (event == 'patch' && data is Map) {
      final payload = data['data'];
      final path = data['path']?.toString() ?? '';
      final seq = int.tryParse(path.replaceAll('/', ''));
      if (seq != null && payload is Map && mounted) {
        setState(() {
          _positions = {..._positions};
          _positions[seq] = Map<String, dynamic>.from(payload);
        });
      }
    }
  }

  Map<String, dynamic>? get _latest {
    if (_positions.isEmpty) return null;
    final lastSeq = _positions.keys.reduce((a, b) => a > b ? a : b);
    return _positions[lastSeq]!;
  }

  Map<String, dynamic>? _telemetry(Map<String, dynamic>? p) {
    if (p == null || p['telemetry'] is! Map) return null;
    return Map<String, dynamic>.from(p['telemetry'] as Map);
  }

  @override
  void dispose() {
    _sub?.cancel();
    _client?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final corridorAsync = ref.watch(corridorProvider);
    final p = _latest;
    final tel = _telemetry(p);

    final speedKmh =
        tel != null ? ((tel['speed_kmh'] as num?) ?? 0).toDouble() : 0.0;
    final distNextKm =
        tel != null ? ((tel['distance_to_next_station_km'] as num?) ?? 0).toDouble() : 0.0;
    final etaMin = speedKmh > 2 && distNextKm > 0 ? distNextKm / speedKmh * 60 : 0.0;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text('${l.watchMode} · ${widget.sessionId}',
            style: const TextStyle(color: CorridorPainter.neonGreen)),
      ),
      body: Column(children: [
        Expanded(child: corridorAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(
              child: Text('$e', style: const TextStyle(color: Colors.redAccent))),
          data: (corridor) => _view(corridor, p, tel),
        )),
        Container(
          color: const Color(0xFF050505),
          padding: const EdgeInsets.all(16),
          child: SafeArea(
            top: false,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min, children: [
              if (p == null)
                Text(l.waitingGps,
                    style: const TextStyle(color: Colors.white70))
              else ...[
                Text(
                  (tel?['pk_formatted'] ?? '–').toString(),
                  style: const TextStyle(
                      fontSize: 26,
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.bold,
                      color: CorridorPainter.neonGreen,
                      shadows: [
                        Shadow(
                            color: CorridorPainter.neonGreen, blurRadius: 12),
                      ]),
                ),
                const SizedBox(height: 4),
                Text(
                  '${speedKmh.toStringAsFixed(0)} km/h · '
                  '${p['status'] ?? ''} · '
                  '${tel?['next_station'] ?? ''}'
                  '${etaMin > 0 ? ' · ${l.etaToNext} ${l.etaMinutes(etaMin.round())}' : ''}',
                  style: const TextStyle(color: Colors.white70),
                ),
                Text(
                  'seq ${p['seq'] ?? '–'} · '
                  '${p['queued'] == true ? l.syncQueued : l.syncActive}',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                ),
              ],
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _view(CorridorData corridor, Map<String, dynamic>? p,
      Map<String, dynamic>? tel) {
    final trains = <TrainDot>[];
    if (tel != null) {
      final rawLoc = p?['raw_location'];
      final pk = (tel['pk_m'] as num?)?.toDouble() ??
          ((tel['distance_from_reghaia_m'] as num?)?.toDouble() ?? 0);
      double? rawLat, rawLon, acc;
      if (rawLoc is Map) {
        rawLat = (rawLoc['lat'] as num?)?.toDouble();
        rawLon = (rawLoc['lng'] as num?)?.toDouble();
        acc = (rawLoc['accuracy_m'] as num?)?.toDouble();
      }
      trains.add(TrainDot(
        pkM: pk,
        rawLat: rawLat,
        rawLon: rawLon,
        accuracyM: acc,
        label: (tel['pk_formatted'] ?? '').toString(),
        // Signal-quality color for the remote train too (shared buckets).
        color: CorridorPainter.signalColor(acc ?? 0),
        // Discrete direction (no raw heading in the sync payload): the
        // painter falls back to rotating the marker along the track tangent.
        direction: (tel['direction'] ?? 'stopped').toString(),
      ));
    }
    // precompute station labels (must not look up inherited widgets during
    // the paint phase)
    final labels = {for (final s in corridor.stations) s: _labelForStation(s)};
    return ZoomableCorridorView(
      corridor: corridor,
      trains: trains,
      stationLabel: (s) => labels[s] ?? s.name,
    );
  }

  String _labelForStation(Station s) {
    final code = Localizations.localeOf(context).languageCode;
    if (code == 'ar') return s.nameAr.isNotEmpty ? s.nameAr : s.name;
    return s.name;
  }
}
