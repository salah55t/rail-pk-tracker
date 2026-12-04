/// Offline-friendly OSM tile provider: every fetched tile is stored in the
/// app documents dir; subsequent loads (and full offline restarts) are served
/// from disk. Failed loads return a transparent tile so the map stays usable
/// offline (corridor, stations and train marker remain visible).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;

/// 1x1 transparent PNG.
const String _kTransparentPngB64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';

class CachingTileProvider extends TileProvider {
  final Directory cacheDir;
  final http.Client _client;

  CachingTileProvider(this.cacheDir, {super.headers})
      : _client = http.Client();

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final url = getTileUrl(coordinates, options);
    final safeName = url.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
    final file = File('${cacheDir.path}/tile_${safeName.substring(max(0, safeName.length - 60))}');
    if (file.existsSync()) {
      return FileImage(file);
    }
    return _RemoteTileImage(url, file, headers, _client);
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }
}

class _RemoteTileImage extends ImageProvider<Object> {
  final String url;
  final File file;
  final Map<String, String> headers;
  final http.Client client;

  _RemoteTileImage(this.url, this.file, this.headers, this.client);

  @override
  Future<Object> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<Object>('$url|$file.path');

  @override
  ImageStreamCompleter loadImage(Object key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _load(key, decode),
      scale: 1.0,
    );
  }

  Future<ui.Codec> _load(Object key, ImageDecoderCallback decode) async {
    Uint8List bytes;
    try {
      final r = await client
          .get(Uri.parse(url), headers: headers)
          .timeout(const Duration(seconds: 8));
      if (r.statusCode == 200 && r.bodyBytes.isNotEmpty) {
        bytes = r.bodyBytes;
        try {
          await file.create(recursive: true);
          await file.writeAsBytes(bytes, flush: true);
        } catch (_) {/* cache write failures are non-fatal */}
      } else {
        bytes = _blank();
      }
    } catch (_) {
      bytes = _blank();
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  Uint8List _blank() => base64Decode(_kTransparentPngB64);
}
