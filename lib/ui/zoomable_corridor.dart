// ignore_for_file: deprecated_member_use

/// Reusable zoomable corridor canvas shared by the main screen and the
/// watch screen. Wraps [CorridorPainter] in an InteractiveViewer and feeds
/// the live zoom factor back to the painter as `viewScale`, so the painter
/// can keep text/dots at a constant on-screen size while the geometry
/// spreads apart — labels never stay crowded at any zoom level.
///
/// Extras:
///  - the projection is computed ONCE per (corridor, viewport size) and
///    shared with the painter, so the locate button can map a raw GPS fix
///    to canvas space with the exact same fit the painter draws;
///  - unbounded panning (infinite boundary margin) so an off-track GPS
///    marker kilometres outside the rail can still be reached;
///  - "show my position" + "full line" round buttons overlaid at the
///    bottom-right corner.
library;

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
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

  /// Cached projection (per corridor + viewport size + rotation flag).
  CorridorProjection? _proj;
  CorridorData? _projCorridor;
  Size _projSize = Size.zero;
  bool _projRotated = false;

  /// Viewport size captured from the last LayoutBuilder pass (used to
  /// center a target point).
  Size _viewport = Size.zero;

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

  void _ensureProjection(Size size) {
    if (_proj != null &&
        identical(_projCorridor, widget.corridor) &&
        _projSize == size &&
        _projRotated == widget.rotateToFit) {
      return;
    }
    _proj = CorridorProjection.build(
      widget.corridor,
      size,
      46,
      const [],
      rotateToFit: widget.rotateToFit,
    );
    _projCorridor = widget.corridor;
    _projSize = size;
    _projRotated = widget.rotateToFit;
  }

  /// First raw GPS fix among the train dots (the device's real position).
  TrainDot? get _rawDot {
    for (final t in widget.trains) {
      if (t.rawLat != null && t.rawLon != null) return t;
    }
    return null;
  }

  void _locate() {
    final t = _rawDot;
    final proj = _proj;
    if (t == null || proj == null || _viewport == Size.zero) return;
    final target = proj.posOfLatLng(t.rawLat!, t.rawLon!);
    _animateTo(target, 5.0);
  }

  void _resetView() {
    _transform.value = Matrix4.identity();
  }

  /// Builds a transform that centers [target] on the viewport at [zoom] and
  /// applies it immediately (instant jump — always reliable).
  void _animateTo(Offset target, double zoom) {
    final z = zoom.clamp(1.0, 16.0).toDouble();
    final m = Matrix4.identity()
      ..translate(_viewport.width / 2, _viewport.height / 2)
      ..scale(z)
      ..translate(-target.dx, -target.dy);
    _transform.value = m;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final viewScale = _transform.value.getMaxScaleOnAxis();
    final hasRaw = _rawDot != null;
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      _viewport = size;
      _ensureProjection(size);
      return Stack(
        children: [
          InteractiveViewer(
            transformationController: _transform,
            // Unbounded panning: an off-track GPS marker kilometres outside
            // the rail stays reachable by panning.
            boundaryMargin: const EdgeInsets.all(double.infinity),
            maxScale: 16,
            minScale: 1.0,
            child: CustomPaint(
              size: size,
              painter: CorridorPainter(
                corridor: widget.corridor,
                trains: widget.trains,
                stationLabel: widget.stationLabel,
                viewScale: viewScale,
                rotateToFit: widget.rotateToFit,
                proj: _proj,
              ),
            ),
          ),
          Positioned(
            bottom: 12,
            right: 12,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasRaw)
                  _RoundBtn(
                    icon: Icons.my_location,
                    tooltip: l?.locateMe ?? 'Show my position',
                    iconColor: const Color(0xFF2196F3),
                    onTap: _locate,
                  ),
                if (hasRaw) const SizedBox(height: 10),
                _RoundBtn(
                  icon: Icons.center_focus_weak,
                  tooltip: l?.fullView ?? 'Full line view',
                  iconColor: Colors.white70,
                  onTap: _resetView,
                ),
              ],
            ),
          ),
        ],
      );
    });
  }
}

class _RoundBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color iconColor;
  final VoidCallback onTap;

  const _RoundBtn({
    required this.icon,
    required this.tooltip,
    required this.iconColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withValues(alpha: 0.55),
        shape: const CircleBorder(
            side: BorderSide(color: Colors.white24, width: 1)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Icon(icon, size: 20, color: iconColor),
          ),
        ),
      ),
    );
  }
}
