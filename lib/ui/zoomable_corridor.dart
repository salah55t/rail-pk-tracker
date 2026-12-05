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

  /// Auto-center on the FIRST live GPS fix (only while the user has not
  /// panned/zoomed yet — identity transform — so we never fight the
  /// user's own navigation). Reset when the dot disappears (tracking
  /// stopped) so a new session auto-centers again.
  bool _autoCentered = false;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
  }

  @override
  void didUpdateWidget(covariant ZoomableCorridorView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_autoCentered && widget.trains.isNotEmpty) {
      _autoCentered = true;
      if (_transform.value.isIdentity()) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _locate();
        });
      }
    }
    if (widget.trains.isEmpty) {
      _autoCentered = false;
    }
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

  /// Builds the live pulse overlay (Google-Maps-style ripple) anchored at
  /// the current dot's screen position, when its fix is fresh. Rendered
  /// OUTSIDE the InteractiveViewer child so the ripple never forces a
  /// repaint of the heavy corridor painter.
  Widget? _buildRipple() {
    TrainDot? pulse;
    for (final t in widget.trains) {
      if (t.fresh) {
        pulse = t;
        break;
      }
    }
    final proj = _proj;
    if (pulse == null || proj == null || _viewport == Size.zero) {
      return null;
    }
    Offset? world;
    if (pulse.trusted) {
      world = proj.posOfPk(widget.corridor, pulse.pkM);
    } else if (pulse.rawLat != null && pulse.rawLon != null) {
      world = proj.posOfLatLng(pulse.rawLat!, pulse.rawLon!);
    }
    if (world == null) return null;
    final screen = _worldToScreen(world);
    final color = pulse.color ??
        (pulse.trusted ? CorridorPainter.neonRed : CorridorPainter.youBlue);
    return Positioned(
      left: screen.dx - 34,
      top: screen.dy - 34,
      width: 68,
      height: 68,
      child: IgnorePointer(
        child: _RippleOverlay(color: color),
      ),
    );
  }

  /// Maps a corridor-canvas point to viewport coordinates through the
  /// current InteractiveViewer transform. The viewer matrix is always
  /// translate+scale (no rotation), so a manual column-major multiply is
  /// exact and avoids extra imports:
  ///   x' = m[0]·x + m[4]·y + m[12]
  ///   y' = m[1]·x + m[5]·y + m[13]
  Offset _worldToScreen(Offset world) {
    final m = _transform.value;
    return Offset(
      m[0] * world.dx + m[4] * world.dy + m[12],
      m[1] * world.dx + m[5] * world.dy + m[13],
    );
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
      final ripple = _buildRipple();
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
          if (ripple != null) ripple,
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

/// Live pulse ripple around the current GPS dot (Google-Maps style): two
/// expanding rings, 1600 ms cycle, driven by its own cheap AnimationController
/// so the heavy corridor painter never repaints for the animation.
class _RippleOverlay extends StatefulWidget {
  final Color color;
  const _RippleOverlay({required this.color});

  @override
  State<_RippleOverlay> createState() => _RippleOverlayState();
}

class _RippleOverlayState extends State<_RippleOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1600))..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) => CustomPaint(
        size: const Size(68, 68),
        painter: _RipplePainter(_ctrl.value, widget.color),
      ),
    );
  }
}

class _RipplePainter extends CustomPainter {
  final double t;
  final Color color;
  _RipplePainter(this.t, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    for (final phase in [t, (t + 0.5) % 1.0]) {
      final ease = Curves.easeOut.transform(phase);
      final r = 8.0 + ease * 24.0;
      final op = (1 - ease) * 0.45;
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..color = color.withValues(alpha: op)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    }
    // solid core so the ripple reads as "this dot is live"
    canvas.drawCircle(c, 4.0, Paint()..color = color.withValues(alpha: 0.9));
  }

  @override
  bool shouldRepaint(covariant _RipplePainter old) =>
      old.t != t || old.color != color;
}
