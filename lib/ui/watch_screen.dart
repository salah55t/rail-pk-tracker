// ignore_for_file: deprecated_member_use

/// Watch mode: live view of the remote (sender) train via RTDB SSE stream,
/// rendered on the same black neon-corridor view (no tiles, no network for
/// the map itself).
///
/// v1.3.1 fixes (the "tracking shows nothing / freezes" bugs):
///  - RTDB REST streaming wraps every put/patch in `{"path": ..., "data": ...}`.
///    The old code treated that envelope as the positions map, so keys
///    "path"/"data" never parsed as seq numbers and EVERY update (including
///    the initial snapshot) was silently dropped. All event shapes are now
///    handled: full snapshot, child upsert, child delete, patch merge.
///  - Instant bootstrap: GET /sessions/<sid>/latest.json before SSE connects,
///    so the position shows in ~1 s instead of waiting for a snapshot.
///  - Live connection chip + "last update N s ago" ticker; silent socket
///    death is detected by the client's keep-alive watchdog and reconnected.
///  - Retry button + clear localized errors (auth/rules hints).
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

enum WatchConn { connecting, open, reconnecting, error }

class WatchScreen extends ConsumerStatefulWidget {
  final String sessionId;
  const WatchScreen({super.key, required this.sessionId});

  @override
  ConsumerState<WatchScreen> createState() => _WatchScreenState();
}

class _WatchScreenState extends ConsumerState<WatchScreen> {
  RtdbClient? _client;
  StreamSubscription<SyncEvent>? _sub;
  Map<int, Map<String, dynamic>> _positions = {};
  WatchConn _conn = WatchConn.connecting;
  String? _connDetail;
  DateTime? _lastDataAt;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {}); // drives the staleness display
    });
    _start();
  }

  Future<void> _start() async {
    if (!mounted) return;
    setState(() {
      _conn = WatchConn.connecting;
      _connDetail = null;
    });
    final cfg = await FirebaseConfig.load();
    if (!cfg.configured) {
      if (!mounted) return;
      setState(() {
        _conn = WatchConn.error;
        _connDetail = 'not_configured';
      });
      return;
    }
    _client?.dispose();
    final client = RtdbClient(cfg);
    _client = client;
    try {
      final signedIn = await client.signInAnonymously();
      if (!signedIn) {
        if (!mounted) return;
        setState(() {
          _conn = WatchConn.error;
          _connDetail = 'auth_failed';
        });
        return;
      }
      // Instant bootstrap: last known payload via the `latest` node.
      final latest = await client.get('/sessions/${widget.sessionId}/latest.json');
      if (latest != null && mounted) {
        final seq = (latest['seq'] ?? 0) as int;
        if (seq > 0) {
          setState(() {
            _positions = {
              seq: Map<String, dynamic>.from(latest),
            };
            _lastDataAt = DateTime.now();
          });
        }
      }
    } catch (_) {
      // keep going: the SSE loop reports its own errors
    }
    _sub?.cancel();
    _sub = client.stream('/sessions/${widget.sessionId}/positions.json')
        .listen(_onEvent, onError: (Object _) {});
  }

  void _onEvent(SyncEvent e) {
    if (!mounted) return;
    switch (e.event) {
      case 'open':
        setState(() {
          _conn = WatchConn.open;
          _connDetail = null;
        });
        return;
      case 'closed':
        setState(() => _conn = WatchConn.reconnecting);
        return;
      case 'keepalive':
        // connection alive even if no new positions
        setState(() {
          if (_conn == WatchConn.reconnecting) _conn = WatchConn.open;
        });
        return;
      case 'cancel':
        setState(() {
          _conn = WatchConn.error;
          _connDetail = 'permission_denied';
        });
        return;
      case 'error':
        final d = e.detail ?? '${e.data ?? ''}';
        setState(() {
          if (_conn != WatchConn.error) _conn = WatchConn.reconnecting;
          _connDetail = d.isEmpty ? null : d;
        });
        return;
      case 'not_configured':
        setState(() {
          _conn = WatchConn.error;
          _connDetail = 'auth_failed';
        });
        return;
      case 'put':
        _applyPut(e.path, e.data);
        return;
      case 'patch':
        _applyPatch(e.path, e.data);
        return;
      default:
        return;
    }
  }

  void _applyPut(String? path, dynamic data) {
    if (path == null) return;
    final p = path == '/' || path.isEmpty ? '' : path;
    if (p.isEmpty) {
      // full snapshot of /positions: {seq: payload, ...} (or null = cleared)
      final pos = <int, Map<String, dynamic>>{};
      if (data is Map) {
        data.forEach((k, v) {
          final seq = int.tryParse('$k');
          if (seq != null && v is Map) pos[seq] = Map<String, dynamic>.from(v);
        });
      }
      if (!mounted) return;
      setState(() {
        _positions = pos;
        if (pos.isNotEmpty) _lastDataAt = DateTime.now();
      });
      return;
    }
    // child write: "/123" -> upsert (or delete when data is null)
    final seq = int.tryParse(p.replaceAll('/', ''));
    if (seq == null) return;
    if (!mounted) return;
    setState(() {
      _positions = {..._positions};
      if (data == null) {
        _positions.remove(seq);
      } else if (data is Map) {
        _positions[seq] = Map<String, dynamic>.from(data);
        _lastDataAt = DateTime.now();
      }
    });
  }

  void _applyPatch(String? path, dynamic data) {
    if (data is! Map) return;
    final p = path ?? '/';
    if (p == '/' || p.isEmpty) {
      // patch on the parent: {seq: partial, ...}
      if (!mounted) return;
      setState(() {
        final next = {..._positions};
        data.forEach((k, v) {
          final seq = int.tryParse('$k');
          if (seq == null || v is! Map) return;
          final cur = next[seq] ?? <String, dynamic>{};
          next[seq] = {...cur, ...Map<String, dynamic>.from(v)};
        });
        _positions = next;
        _lastDataAt = DateTime.now();
      });
      return;
    }
    final seq = int.tryParse(p.replaceAll('/', ''));
    if (seq == null) return;
    if (!mounted) return;
    setState(() {
      _positions = {..._positions};
      final cur = _positions[seq] ?? <String, dynamic>{};
      _positions[seq] = {...cur, ...Map<String, dynamic>.from(data)};
      _lastDataAt = DateTime.now();
    });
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

  int get _ageSeconds {
    final t = _lastDataAt;
    if (t == null) return -1;
    return DateTime.now().difference(t).inSeconds;
  }

  @override
  void dispose() {
    _ticker?.cancel();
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
    final age = _ageSeconds;

    final speedKmh =
        tel != null ? ((tel['speed_kmh'] as num?) ?? 0).toDouble() : 0.0;
    final distNextKm =
        tel != null ? ((tel['distance_to_next_station_km'] as num?) ?? 0).toDouble() : 0.0;
    final etaMin = speedKmh > 2 && distNextKm > 0 ? distNextKm / speedKmh * 60 : 0.0;

    final (connColor, connText) = switch (_conn) {
      WatchConn.open => (Colors.greenAccent, l.watchConnOpen),
      WatchConn.connecting => (Colors.orangeAccent, l.watchConnConnecting),
      WatchConn.reconnecting => (Colors.orangeAccent, l.watchReconnecting),
      WatchConn.error => (Colors.redAccent, l.watchConnError),
    };

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text('${l.watchMode} · ${widget.sessionId}',
            style: const TextStyle(color: CorridorPainter.neonGreen)),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Center(
              child: Text(connText,
                  style: TextStyle(fontSize: 12, color: connColor)),
            ),
          ),
        ],
      ),
      floatingActionButton: _conn == WatchConn.error
          ? FloatingActionButton.extended(
              backgroundColor: Colors.redAccent.shade200,
              onPressed: _start,
              label: Text(l.retry),
              icon: const Icon(Icons.refresh),
            )
          : null,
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
              if (_connDetail != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    _connDetail == 'auth_failed'
                        ? l.errAuthFailed
                        : _connDetail == 'permission_denied'
                            ? l.errRtdbWrite
                            : '${l.watchConnError}: $_connDetail',
                    style: const TextStyle(fontSize: 11, color: Colors.redAccent),
                  ),
                ),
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
                const SizedBox(height: 4),
                Text(
                  age < 0
                      ? l.watchReconnecting
                      : age <= 60
                          ? l.lastUpdateSeconds(age)
                          : '${l.lastUpdateSeconds(age)} — ${l.watchStaleWarning}',
                  style: TextStyle(
                      fontSize: 12,
                      color: age < 0
                          ? Colors.grey
                          : age <= 60
                              ? Colors.greenAccent
                              : age <= 150
                                  ? Colors.orangeAccent
                                  : Colors.redAccent),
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
