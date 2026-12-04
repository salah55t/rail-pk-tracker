/// Watch mode: live view of the remote (sender) train via RTDB SSE stream.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/corridor.dart';
import '../providers/providers.dart';
import '../services/sync/rtdb_client.dart';
import 'caching_tile_provider.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';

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
  CachingTileProvider? _tileProvider;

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
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/tilecache_watch');
    await dir.create(recursive: true);
    if (mounted) {
      setState(() => _tileProvider = CachingTileProvider(dir));
    }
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

    return Scaffold(
      appBar: AppBar(title: Text('${l.watchMode} · ${widget.sessionId}')),
      body: Column(children: [
        Expanded(child: corridorAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text('$e')),
          data: (corridor) => _map(corridor, p),
        )),
        Container(
          color: Colors.white,
          padding: const EdgeInsets.all(16),
          child: SafeArea(
            top: false,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min,
                children: [
              if (p == null)
                Text(l.waitingGps)
              else ...[
                Text(
                  (p['telemetry']?['pk_formatted'] ?? '–').toString(),
                  style: const TextStyle(fontSize: 26, fontFamily: 'monospace',
                      fontWeight: FontWeight.bold),
                ),
                Text(
                  '${(p['telemetry']?['speed_kmh'] ?? 0).toStringAsFixed(0)} km/h · '
                  '${p['status'] ?? ''} · '
                  '${p['telemetry']?['next_station'] ?? ''} · '
                  'seq ${p['seq'] ?? '–'} · '
                  'queued ${p['queued'] == true ? '1' : '0'}',
                ),
              ],
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _map(CorridorData corridor, Map<String, dynamic>? p) {
    final points = corridor.coords.map((c) => LatLng(c[0], c[1])).toList();
    LatLng center = points.isNotEmpty ? points[points.length ~/ 2] : const LatLng(36.4, 4.6);
    if (p != null && p['snapped_location'] is Map) {
      final loc = p['snapped_location'] as Map;
      center = LatLng((loc['lat'] as num).toDouble(), (loc['lng'] as num).toDouble());
    }
    return FlutterMap(
      options: MapOptions(initialCenter: center, initialZoom: 11),
      children: [
        if (_tileProvider != null)
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            tileProvider: _tileProvider!,
            maxNativeZoom: 19,
          ),
        PolylineLayer(polylines: [
          Polyline(points: points, strokeWidth: 3, color: Colors.indigo),
        ]),
        if (p != null && p['snapped_location'] is Map)
          MarkerLayer(markers: [
            Marker(
              point: center,
              width: 40,
              height: 40,
              child: const Icon(Icons.train, color: Colors.deepPurple, size: 36),
            ),
          ]),
      ],
    );
  }
}
