/// Main map screen: corridor polyline + live train marker + HUD.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:rail_pk_tracker/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:path_provider/path_provider.dart';

import '../models/corridor.dart';
import '../providers/providers.dart';
import '../services/settings_service.dart';
import 'caching_tile_provider.dart';
import 'pairing_screen.dart';
import 'settings_screen.dart';

class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen> {
  final MapController _mapController = MapController();
  CachingTileProvider? _tileProvider;
  bool _tracking = false;

  @override
  void initState() {
    super.initState();
    _initTileProvider();
  }

  Future<void> _initTileProvider() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/tilecache');
    await dir.create(recursive: true);
    if (mounted) {
      setState(() {
        _tileProvider = CachingTileProvider(dir);
      });
    }
  }

  Future<bool> _ensurePermissions() async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.unableToDetermine) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      return false;
    }
    // Two-step background permission: rationale dialog first.
    if (perm == LocationPermission.whileInUse) {
      if (!mounted) return false;
      final l = AppLocalizations.of(context)!;
      final goOn = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(l.permissionNeeded),
          content: Text(l.backgroundRationale),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l.cancel)),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(l.ok)),
          ],
        ),
      );
      if (goOn == true && mounted) {
        await Geolocator.requestPermission();
      }
    }
    return true;
  }

  Future<void> _toggleTracking() async {
    final runner = ref.read(backgroundRunnerProvider);
    if (_tracking) {
      await runner.stop();
      if (mounted) setState(() => _tracking = false);
      return;
    }
    final ok = await _ensurePermissions();
    if (!ok && mounted) {
      final l = AppLocalizations.of(context)!;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l.permissionNeeded)));
      return;
    }
    await runner.configureAndStart();
    if (mounted) setState(() => _tracking = true);
  }

  String _statusText(String status, AppLocalizations l) {
    switch (status) {
      case 'onTrack':
        return l.statusOnTrack;
      case 'offTrack':
        return l.statusOffTrack;
      case 'estimated':
        return l.statusEstimated;
      case 'lowAccuracy':
        return l.statusLowAccuracy;
      case 'noFix':
        return l.statusNoFix;
      case 'stopped':
        return l.statusStopped;
    }
    return l.statusNoFix;
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'onTrack':
        return Colors.green.shade700;
      case 'estimated':
        return Colors.orange.shade700;
      case 'offTrack':
        return Colors.red.shade700;
      case 'lowAccuracy':
        return Colors.amber.shade800;
      case 'stopped':
        return Colors.blueGrey;
      default:
        return Colors.grey.shade600;
    }
  }

  String _directionText(String d, AppLocalizations l) {
    switch (d) {
      case 'eastbound':
        return l.directionEast;
      case 'westbound':
        return l.directionWest;
      default:
        return l.directionStopped;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final corridorAsync = ref.watch(corridorProvider);
    final snapAsync = ref.watch(snapStateProvider);
    final settings = ref.watch(appSettingsProvider);

    final snap = snapAsync.asData?.value;
    final hasFix = snap != null && (snap['raw_lat'] as double? ?? 0) != 0;

    return Scaffold(
      appBar: AppBar(
        title: Text(l.appName),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: l.settings,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const SettingsScreen())),
          ),
          IconButton(
            icon: const Icon(Icons.link),
            tooltip: l.pairing,
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => const PairingScreen())),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(child: corridorAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text('Corridor load error: $e')),
            data: (corridor) => _buildMap(corridor, snap, hasFix),
          )),
          _buildHud(l, snap, hasFix, settings),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        icon: Icon(_tracking ? Icons.stop : Icons.play_arrow),
        label: Text(_tracking ? l.stopTracking : l.startTracking),
        onPressed: _toggleTracking,
      ),
    );
  }

  Widget _buildMap(CorridorData corridor, Map<String, dynamic>? snap, bool hasFix) {
    final points = corridor.coords.map((c) => LatLng(c[0], c[1])).toList();
    LatLng center = points.isNotEmpty
        ? points[points.length ~/ 2]
        : const LatLng(36.4, 4.6);
    if (hasFix && snap != null) {
      center = LatLng(snap['snapped_lat'] as double, snap['snapped_lon'] as double);
    }
    final List<Marker> markers = [];
    if (hasFix && snap != null) {
      markers.add(Marker(
        point: LatLng(snap['snapped_lat'] as double, snap['snapped_lon'] as double),
        width: 40,
        height: 40,
        child: const Icon(Icons.train, color: Colors.redAccent, size: 36),
      ));
      markers.add(Marker(
        point: LatLng(snap['raw_lat'] as double, snap['raw_lon'] as double),
        width: 24,
        height: 24,
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.blue.withValues(alpha: 0.4),
            border: Border.all(color: Colors.blue, width: 2),
          ),
        ),
      ));
    }
    final stationMarkers = corridor.stations
        .map((s) => Marker(
              point: LatLng(s.lat, s.lon),
              width: 220,
              height: 30,
              alignment: Alignment.topCenter,
              child: Row(children: [
                const Icon(Icons.arrow_drop_down, size: 18, color: Colors.blueGrey),
                Expanded(
                  child: Text(
                    s.nameAr.isNotEmpty ? '${s.name} / ${s.nameAr}' : s.name,
                    style: const TextStyle(fontSize: 10, color: Colors.blueGrey),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ]),
            ))
        .toList();

    return Stack(children: [
      FlutterMap(
        mapController: _mapController,
        options: MapOptions(
          initialCenter: center,
          initialZoom: 11,
          interactionOptions: const InteractionOptions(flags: InteractiveFlag.all),
        ),
        children: [
          if (_tileProvider != null)
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              tileProvider: _tileProvider!,
              maxNativeZoom: 19,
            ),
          PolylineLayer(
            polylines: [
              Polyline(
                points: points,
                strokeWidth: 3,
                color: Colors.indigo,
              ),
            ],
          ),
          MarkerLayer(markers: [...stationMarkers, ...markers]),
        ],
      ),
      Positioned(
        right: 12,
        top: 12,
        child: FloatingActionButton.small(
          heroTag: 'recenter',
          onPressed: () => _mapController.move(center, 12),
          child: const Icon(Icons.my_location),
        ),
      ),
    ]);
  }

  Widget _buildHud(AppLocalizations l, Map<String, dynamic>? snap, bool hasFix,
      AppSettings settings) {
    final queueCount = snap != null ? (snap['queued'] as int? ?? 0) : 0;
    final status = snap != null ? (snap['status'] as String? ?? 'noFix') : 'noFix';
    final synced = settings.pairingCode != null;
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(l.pkLabel,
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade700)),
                Text(
                  hasFix
                      ? (snap?['pk_formatted'] as String? ?? l.dataUnknown)
                      : l.waitingGps,
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold,
                      fontFamily: 'monospace'),
                ),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Chip(
                avatar: Icon(_iconFor(status), size: 16, color: Colors.white),
                label: Text(_statusText(status, l),
                    style: TextStyle(color: Colors.white, fontSize: 12)),
                backgroundColor: _statusColor(status),
              ),
              Text('${l.speedLabel}: ${((snap?['speed_kmh'] as num?) ?? 0).round()} km/h',
                  style: const TextStyle(fontSize: 13)),
            ]),
          ]),
          const SizedBox(height: 4),
          Text(
            hasFix
                ? '${_directionText(snap?['direction'] as String? ?? 'stopped', l)}'
                    ' | ${l.nextStation}: ${_stationName(snap)} '
                    '(${l.distanceToNext(((snap?['distance_to_next_km'] as num?) ?? 0).toStringAsFixed(1))})'
                : '${l.accuracy}: ${((snap?['accuracy_m'] as num?) ?? 0).toStringAsFixed(0)} m',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 2),
          Text(
            !synced && queueCount == 0
                ? l.syncDisabled
                : queueCount > 0
                    ? l.queuedPackets(queueCount)
                    : l.syncActive,
            style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
          ),
        ]),
      ),
    );
  }

  String _stationName(Map<String, dynamic>? snap) {
    if (snap == null) return '–';
    final ar = snap['next_station_ar'] as String? ?? '';
    final fr = snap['next_station'] as String? ?? '';
    if (ar.isNotEmpty && fr.isNotEmpty) return '$fr / $ar';
    return fr.isEmpty ? '–' : fr;
  }

  IconData _iconFor(String status) {
    switch (status) {
      case 'onTrack':
        return Icons.check_circle;
      case 'estimated':
        return Icons.timer;
      case 'offTrack':
        return Icons.error;
      case 'lowAccuracy':
        return Icons.gps_off;
      case 'stopped':
        return Icons.pause_circle;
      default:
        return Icons.help;
    }
  }
}
