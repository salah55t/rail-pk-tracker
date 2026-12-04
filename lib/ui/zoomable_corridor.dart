// ignore_for_file: deprecated_member_use

/// Reusable zoomable corridor canvas shared by the main screen and the
/// watch screen. Wraps [CorridorPainter] in an InteractiveViewer and feeds
/// the live zoom factor back to the painter as `viewScale`, so the painter
/// can keep text/dots at a constant on-screen size while the geometry
/// spreads apart — labels never stay crowded at any zoom level.
library;

import 'package:flutter/material.dart';

import '../models/corridor.dart';
import 'corridor_painter.dart';

class ZoomableCorridorView extends StatefulWidget {
  final CorridorData corridor;
  final List<TrainDot> trains;
  final String Function(Station) stationLabel;

  /// Allow the 90° strip rotation when it yields a bigger fit
  /// (portrait phone with a wide line). False forces the north-up view.
  final bool rotateToFit;

  const ZoomableCorridorView({
    super.key,
    required this.corridor,
    required this.trains,
    required this.stationLabel,
    this.rotateToFit = true,
  });

  @override
  State<ZoomableCorridorView> createState() => _ZoomableCorridorViewState();
}

class _ZoomableCorridorViewState extends State<ZoomableCorridorView> {
  final TransformationController _transform = TransformationController();

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
  }

  void _onTransformChanged() {
    if (mounted) setState(() {}); // cheap repaint with the new zoom factor
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final viewScale = _transform.value.getMaxScaleOnAxis();
    return InteractiveViewer(
      transformationController: _transform,
      boundaryMargin: const EdgeInsets.all(120),
      maxScale: 16,
      minScale: 1.0,
      child: CustomPaint(
        size: Size.infinite,
        painter: CorridorPainter(
          corridor: widget.corridor,
          trains: widget.trains,
          stationLabel: widget.stationLabel,
          viewScale: viewScale,
          rotateToFit: widget.rotateToFit,
        ),
      ),
    );
  }
}
