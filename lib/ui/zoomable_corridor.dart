// ignore_for_file: deprecated_member_use

/// Professional map canvas (v1.3.8 "pro map") shared by the main screen and
/// the watch screen. Built after the open-source state of the art:
///
///  - flutter_map (fleaflet) gesture engine: a raw Matrix4 camera driven by
///    a ScaleGestureRecognizer — one-finger pan, pinch zoom and TWO-FINGER
///    ROTATE, all composed as pre-multiplied transforms around the gesture
///    focal point (docs.fleaflet.dev "InteractionOptions", rotation flag).
///  - OsmAnd orientation modes: North-is-up / Movement-direction /
///    Compass-direction, with a manual two-finger rotation overriding the
///    active mode until the compass button is tapped again
///    (osmand.net/docs/user/map/interact-with-map).
///  - Google-Maps label practice: text and pins are counter-rotated by the
///    painter ([CorridorPainter.bearingRad]) so they never rotate with the
///    map; the camera auto-follows the live dot in movement/compass modes
///    and hands control back the moment the user drags.
///  - Device compass via the flutter_compass plugin (heading 0-360°),
///    circularly low-pass smoothed for a calm rotation.
///
/// Camera rules (all inherited from the v1.3.x canvas):
///  - the projection is computed ONCE per (corridor, viewport) and shared
///    with the painter, so buttons map GPS fixes with the exact same fit;
///  - unbounded panning: an off-track GPS marker kilometres outside the
///    rail stays reachable, and reference points dropped far off the rail
///    (long-press anywhere) are reachable too;
///  - "show my position" + "full line" + reference-point buttons overlaid
///    bottom-right, the orientation compass top-right.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show MatrixUtils;
import 'package:flutter_compass/flutter_compass.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_localizations.dart';
import '../models/corridor.dart';
import '../services/track_recorder_service.dart' show MapTrack;
import '../services/waypoint_service.dart';
import 'corridor_painter.dart';
import 'liquid_glass.dart';

/// Map orientation modes (OsmAnd naming, Google-Maps behavior).
enum MapOrientMode { north, train, compass }

/// External handle for programmatic camera moves (the reference-point
/// management sheet calls [centerOnLatLng] to fly to a saved pin).
class MapViewController {
  _ZoomableCorridorViewState? _state;
  void _attach(_ZoomableCorridorViewState s) => _state = s;
  void _detach(_ZoomableCorridorViewState s) {
    if (identical(_state, s)) _state = null;
  }

  /// Centers the camera on a geographic point at [zoom] (keeps bearing).
  void centerOnLatLng(double lat, double lon, {double zoom = 10}) {
    _state?.centerOnLatLng(lat, lon, zoom: zoom);
  }
}

class ZoomableCorridorView extends StatefulWidget {
  final CorridorData corridor;
  final List<TrainDot> trains;
  final String Function(Station) stationLabel;

  /// Allow the 90° strip rotation when it yields a bigger fit
  /// (portrait phone with a wide line). False forces the north-up view.
  final bool rotateToFit;

  /// v1.3.8: user reference points rendered as amber pins (even far away
  /// from the rail).
  final List<RefPoint> waypoints;

  /// Movement heading in degrees (course over ground) for the TRAIN
  /// orientation mode. null keeps the current bearing (train stopped).
  final double? trainHeadingDeg;

  /// A LONG-PRESS on the map dropped a pin at this geographic position —
  /// the host opens the naming dialog.
  final void Function(double lat, double lon)? onAddWaypoint;

  /// Opens the reference-points management sheet.
  final VoidCallback? onManageWaypoints;

  /// Optional controller for programmatic camera moves.
  final MapViewController? controller;

  /// v1.4.5: recorded GPS tracks drawn over the map (see [MapTrack]).
  final List<MapTrack> tracks;

  /// v1.4.5: true while a track is being recorded (record button turns red).
  final bool recording;

  /// v1.4.5: tap on the record button — starts or stops a recording.
  final VoidCallback? onToggleRecording;

  /// v1.4.5: opens the saved-tracks management sheet.
  final VoidCallback? onManageTracks;

  const ZoomableCorridorView({
    super.key,
    required this.corridor,
    required this.trains,
    required this.stationLabel,
    this.rotateToFit = true,
    this.waypoints = const [],
    this.trainHeadingDeg,
    this.onAddWaypoint,
    this.onManageWaypoints,
    this.controller,
    this.tracks = const [],
    this.recording = false,
    this.onToggleRecording,
    this.onManageTracks,
  });

  @override
  State<ZoomableCorridorView> createState() => _ZoomableCorridorViewState();
}

class _ZoomableCorridorViewState extends State<ZoomableCorridorView>
    with SingleTickerProviderStateMixin {
  /// Zoom limits: 1.0 = full-line fit view (unchanged legacy behavior),
  /// CorridorPainter.maxViewScale = deep street-level zoom (v1.4.5 user
  /// request: "امكانية التقريب اكثر" so pins can be dropped inside streets).
  static const double _minScale = 1.0;
  static const double _maxScale = CorridorPainter.maxViewScale;
  static const _prefsKey = 'map_orient_mode';

  /// The camera: screen = _matrix * world(canvas) coordinates. Full affine
  /// translate + rotate + scale (the old InteractiveViewer only allowed
  /// translate + scale).
  Matrix4 _matrix = Matrix4.identity();

  /// Cached projection (per corridor + viewport size + rotation flag).
  CorridorProjection? _proj;
  CorridorData? _projCorridor;
  Size _projSize = Size.zero;
  bool _projRotated = false;

  /// Viewport size captured from the last LayoutBuilder pass.
  Size _viewport = Size.zero;

  /// Auto-center on the FIRST live GPS fix (only while the camera is still
  /// identity, i.e. the user has not navigated yet). Reset when the dot
  /// disappears so a new session auto-centers again.
  bool _autoCentered = false;

  // ---- gesture bookkeeping (flutter_map practice: deltas of the
  // ---- cumulative ScaleUpdateDetails values between frames)
  Offset _lastFocal = Offset.zero;
  double _lastScale = 1.0;
  double _lastRot = 0.0;
  bool _gestureActive = false;
  Offset? _doubleTapPos;

  // ---- orientation state
  MapOrientMode _mode = MapOrientMode.north;
  bool _manualActive = false;
  bool _followUser = false;
  StreamSubscription<CompassEvent>? _compassSub;
  double? _compassHeadingDeg; // low-pass smoothed device heading

  /// v1.4.6 compass accuracy gate: true while the magnetometer reports an
  /// unreliable/low-quality status — the map keeps rotating with the last
  /// good heading and the compass button shows the calibration hint
  /// (amber ring + figure-8 tooltip).
  bool _compassNeedsCalib = false;

  /// Last bearing actually applied to the camera (radians) — reference for
  /// the deadband so micro-jitter never rebuilds the matrix at 30 Hz.
  double? _appliedBearingRad;

  late final AnimationController _anim = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 260));

  // Parametric camera tween (the SDK has no MatrixTween): every camera this
  // canvas produces decomposes exactly into zoom + bearing + world center,
  // so animations interpolate the PARAMETERS (log-zoom, shortest-path
  // bearing, linear center) and rebuild the matrix per tick.
  _Cam? _camFrom;
  _Cam? _camTo;

  @override
  void initState() {
    super.initState();
    _anim.addListener(_onAnimTick);
    widget.controller?._attach(this);
    _loadMode();
    // Device compass (flutter_compass): heading 0-360°, ~30 Hz. The stream
    // is cheap; events are only APPLIED in compass mode.
    _compassSub = FlutterCompass.events?.listen(_onCompass);
  }

  @override
  void dispose() {
    widget.controller?._detach(this);
    _compassSub?.cancel();
    _anim.removeListener(_onAnimTick);
    _anim.dispose();
    super.dispose();
  }

  void _onAnimTick() {
    final a = _camFrom;
    final b = _camTo;
    if (a == null || b == null || _viewport == Size.zero) return;
    final t = Curves.easeOutCubic.transform(_anim.value);
    final zoom = _lerpZoom(a.zoom, b.zoom, t);
    final bearing = _lerpRad(a.bearing, b.bearing, t);
    final wc = Offset.lerp(a.worldCenter, b.worldCenter, t)!;
    setState(() {
      _matrix = _compose(zoom: zoom, bearing: bearing, worldCenter: wc);
    });
  }

  Future<void> _loadMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final v = prefs.getInt(_prefsKey) ?? 0;
      if (!mounted || v < 0 || v >= MapOrientMode.values.length) return;
      setState(() => _mode = MapOrientMode.values[v]);
    } catch (_) {
      // non-fatal: default mode stays north
    }
  }

  Future<void> _setMode(MapOrientMode m) async {
    setState(() {
      _mode = m;
      _manualActive = false;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefsKey, m.index);
    } catch (_) {}
    if (!mounted) return; // async gap above — never touch state after dispose
    switch (m) {
      case MapOrientMode.north:
        _followUser = false;
        _animateBearingTo(0);
        break;
      case MapOrientMode.train:
        _followUser = true;
        // Course over ground only — while the train is stopped there is no
        // heading, so the current bearing is kept until movement resumes.
        final h = widget.trainHeadingDeg;
        if (h != null) _animateBearingTo(_thetaForHeadingDeg(h));
        break;
      case MapOrientMode.compass:
        _followUser = true;
        final h = _compassHeadingDeg;
        if (h != null) _animateBearingTo(_thetaForHeadingDeg(h));
        break;
    }
  }

  /// Cycles north → train → compass → north (the orientation button).
  void _cycleMode() {
    switch (_mode) {
      case MapOrientMode.north:
        _setMode(MapOrientMode.train);
        break;
      case MapOrientMode.train:
        _setMode(MapOrientMode.compass);
        break;
      case MapOrientMode.compass:
        _setMode(MapOrientMode.north);
        break;
    }
  }

  /// v1.4.6 precision compass pipeline (this app is Android-only, so the
  /// plugin's Android accuracy semantics apply):
  ///  - `headingForCamera` is preferred over `heading`: the plugin computes
  ///    it for exactly this use (map camera) and it stays correct in
  ///    landscape / split-screen because it is compensated by the CURRENT
  ///    display rotation, while `heading` is portrait-fixed;
  ///  - samples whose sensor accuracy is UNRELIABLE (0) are dropped and
  ///    light the calibration hint; LOW (1) keeps the hint on;
  ///  - an ADAPTIVE circular low-pass replaces the old fixed 0.25 alpha:
  ///    small sensor noise is damped hard (calm needle) while a real turn
  ///    passes through almost instantly (responsive) — the classic
  ///    delta-adaptive heading filter;
  ///  - a 0.4° deadband stops camera rebuilds for sub-jitter changes.
  void _onCompass(CompassEvent e) {
    final h = e.headingForCamera ?? e.heading;
    if (h == null || h.isNaN) return;
    final acc = e.accuracy;
    if (acc != null && acc <= 0.0) {
      // SENSOR_STATUS_UNRELIABLE — throw the sample away, ask to calibrate.
      if (!_compassNeedsCalib && mounted) {
        setState(() => _compassNeedsCalib = true);
      }
      return;
    }
    final lowQuality = acc != null && acc <= 1.0;
    if (lowQuality != _compassNeedsCalib && mounted) {
      setState(() => _compassNeedsCalib = lowQuality);
    }
    // Adaptive circular low-pass (alpha 0.10..0.65).
    final prev = _compassHeadingDeg;
    final delta = prev == null ? 180.0 : _angleDeltaDeg(prev, h).abs();
    final alpha = (0.10 + delta / 45.0).clamp(0.10, 0.65).toDouble();
    final smooth = prev == null ? h : _lerpAngleDeg(prev, h, alpha);
    _compassHeadingDeg = smooth;
    if (_mode == MapOrientMode.compass &&
        !_manualActive &&
        !_gestureActive &&
        mounted) {
      _applyBearing(_thetaForHeadingDeg(smooth));
    }
  }

  // ------------------------------------------------------------------
  // Camera math
  // ------------------------------------------------------------------

  /// Current map bearing (radians, clockwise on screen) from the matrix.
  double get _bearing {
    final m = _matrix.storage;
    return math.atan2(m[1], m[0]);
  }

  /// Geographic heading (deg, clockwise from north) -> camera rotation
  /// (radians) so that direction points UP on screen under the current
  /// projection (handles the 90° strip fit as well).
  double _thetaForHeadingDeg(double h) {
    final proj = _proj;
    if (proj == null) return 0;
    return -math.pi / 2 - proj.headingToCanvasAngle(h);
  }

  Offset _worldAtCenter() {
    try {
      final inv = Matrix4.zero()..copyInverse(_matrix);
      return MatrixUtils.transformPoint(
          inv, _viewport.center(Offset.zero));
    } catch (_) {
      return Offset.zero;
    }
  }

  /// Builds the camera matrix: worldCenter maps to the viewport center at
  /// [zoom] with [bearing] rotation.
  Matrix4 _compose({
    required double zoom,
    required double bearing,
    required Offset worldCenter,
  }) {
    return Matrix4.identity()
      ..translate(_viewport.width / 2, _viewport.height / 2)
      ..rotateZ(bearing)
      ..scale(zoom)
      ..translate(-worldCenter.dx, -worldCenter.dy);
  }

  void _setMatrix(Matrix4 m) {
    setState(() => _matrix = m);
  }

  /// Instant bearing change keeping zoom + world center (compass stream).
  void _applyBearing(double theta) {
    if (_viewport == Size.zero || _proj == null) return;
    // v1.4.6 deadband: skip sub-0.4° updates — kills the residual
    // magnetometer micro-jitter without perceptible lag.
    final applied = _appliedBearingRad;
    if (applied != null &&
        (theta - applied).abs() < 0.4 * math.pi / 180.0) {
      return;
    }
    _appliedBearingRad = theta;
    final z =
        _matrix.getMaxScaleOnAxis().clamp(_minScale, _maxScale).toDouble();
    _setMatrix(
        _compose(zoom: z, bearing: theta, worldCenter: _worldAtCenter()));
  }

  void _animateMatrix(Matrix4 target) {
    if (_viewport == Size.zero) return;
    _camFrom = _Cam.fromMatrix(_matrix, _viewport);
    _camTo = _Cam.fromMatrix(target, _viewport);
    _anim.forward(from: 0);
  }

  /// Smooth "rotate in place" — keeps zoom + world center, animates bearing.
  void _animateBearingTo(double theta) {
    if (_viewport == Size.zero || _proj == null) return;
    _appliedBearingRad = theta; // keep the deadband reference truthful
    final z =
        _matrix.getMaxScaleOnAxis().clamp(_minScale, _maxScale).toDouble();
    _animateMatrix(
        _compose(zoom: z, bearing: theta, worldCenter: _worldAtCenter()));
  }

  // ------------------------------------------------------------------
  // Gestures
  // ------------------------------------------------------------------

  void _onScaleStart(ScaleStartDetails d) {
    _anim.stop();
    _gestureActive = true;
    _lastFocal = d.localFocalPoint;
    _lastScale = 1.0;
    _lastRot = 0.0;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    final before = _matrix;
    var next = before;

    // 1) Pan by the focal-point delta (screen-space pre-multiplication).
    final delta = d.localFocalPoint - _lastFocal;
    if (delta != Offset.zero) {
      next = Matrix4.translationValues(delta.dx, delta.dy, 0) * next;
      // One-finger drag = the user navigating: hand control back from the
      // auto-follow (Google-Maps behavior). Pinch/rotate keep following.
      if (d.pointerCount == 1 && _followUser) {
        _followUser = false;
      }
    }

    // 2) Pinch zoom around the focal point (two fingers).
    if (d.pointerCount >= 2 && d.scale > 0 && _lastScale > 0) {
      final s = d.scale / _lastScale;
      if (s != 1.0) {
        final z = next.getMaxScaleOnAxis();
        final z2 = (z * s).clamp(_minScale, _maxScale);
        final eff = z > 0 ? z2 / z : 1.0;
        final f = d.localFocalPoint;
        next = (Matrix4.identity()
              ..translate(f.dx, f.dy)
              ..scale(eff)
              ..translate(-f.dx, -f.dy)) *
            next;
      }
    }

    // 3) Two-finger rotation (flutter_map gesture engine practice).
    //    A manual rotation overrides the train/compass modes until the
    //    orientation button is tapped again (OsmAnd "manually rotated").
    if (d.pointerCount >= 2) {
      final dr = d.rotation - _lastRot;
      if (dr.abs() > 0.0005) {
        final f = d.localFocalPoint;
        next = (Matrix4.identity()
              ..translate(f.dx, f.dy)
              ..rotateZ(dr)
              ..translate(-f.dx, -f.dy)) *
            next;
        _manualActive = true;
      }
    }

    _lastFocal = d.localFocalPoint;
    _lastScale = d.scale;
    _lastRot = d.rotation;
    if (next != before) _setMatrix(next);
  }

  void _onScaleEnd(ScaleEndDetails d) {
    _gestureActive = false;
  }

  void _onDoubleTapDown(TapDownDetails d) => _doubleTapPos = d.localPosition;

  void _onDoubleTap() {
    final f = _doubleTapPos ?? _viewport.center(Offset.zero);
    final z = _matrix.getMaxScaleOnAxis();
    if (z <= 0) return;
    final z2 = (z * 1.7).clamp(_minScale, _maxScale);
    if ((z2 - z).abs() < 0.001) return;
    final target = (Matrix4.identity()
          ..translate(f.dx, f.dy)
          ..scale(z2 / z)
          ..translate(-f.dx, -f.dy)) *
        _matrix;
    _animateMatrix(target);
  }

  /// Long-press anywhere (on the rail, beside it or kilometres away) drops
  /// a reference point at that exact geographic position.
  void _onLongPressStart(LongPressStartDetails d) {
    try {
      final inv = Matrix4.zero()..copyInverse(_matrix);
      final world = MatrixUtils.transformPoint(inv, d.localPosition);
      final proj = _proj;
      if (proj == null) return;
      final ll = proj.latLngOfPos(world);
      if (ll == null) return;
      widget.onAddWaypoint?.call(ll.$1, ll.$2);
    } catch (_) {
      // singular matrix / degenerate projection — ignore
    }
  }

  // ------------------------------------------------------------------
  // Camera moves (buttons / controller)
  // ------------------------------------------------------------------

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
    final z = math
        .max(_matrix.getMaxScaleOnAxis(), 5.0)
        .clamp(_minScale, _maxScale)
        .toDouble();
    setState(() => _followUser = true);
    _animateMatrix(_compose(zoom: z, bearing: _bearing, worldCenter: target));
  }

  void _resetView() {
    setState(() => _followUser = false);
    _animateMatrix(Matrix4.identity());
  }

  /// Public (via [MapViewController]): fly to a saved reference point.
  void centerOnLatLng(double lat, double lon, {double zoom = 10}) {
    final proj = _proj;
    if (proj == null || _viewport == Size.zero) return;
    final target = proj.posOfLatLng(lat, lon);
    final z = zoom.clamp(_minScale, _maxScale).toDouble();
    _animateMatrix(_compose(zoom: z, bearing: _bearing, worldCenter: target));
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

  /// Live pulse ripple anchored at the current dot's screen position
  /// (through the FULL camera matrix — rotation included).
  Widget? _buildRipple() {
    TrainDot? pulse;
    for (final t in widget.trains) {
      if (t.fresh) {
        pulse = t;
        break;
      }
    }
    final proj = _proj;
    if (pulse == null || proj == null || _viewport == Size.zero) return null;
    Offset? world;
    if (pulse.trusted) {
      world = proj.posOfPk(widget.corridor, pulse.pkM);
    } else if (pulse.rawLat != null && pulse.rawLon != null) {
      world = proj.posOfLatLng(pulse.rawLat!, pulse.rawLon!);
    }
    if (world == null) return null;
    final screen = MatrixUtils.transformPoint(_matrix, world);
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

  @override
  void didUpdateWidget(covariant ZoomableCorridorView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Strip-view toggle: the projection re-fits, so reset the camera.
    if (oldWidget.rotateToFit != widget.rotateToFit) {
      _proj = null;
      _matrix = Matrix4.identity();
      _manualActive = false;
    }
    if (!_autoCentered && widget.trains.isNotEmpty) {
      _autoCentered = true;
      if (_matrix.isIdentity()) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _locate();
        });
      }
    }
    if (widget.trains.isEmpty) {
      _autoCentered = false;
    }

    // Auto-follow (Google-Maps navigation): in train/compass modes the
    // camera sticks to the live dot unless the user is dragging.
    if (_followUser &&
        !_gestureActive &&
        !_manualActive &&
        _mode != MapOrientMode.north &&
        _anim.status != AnimationStatus.forward &&
        _proj != null &&
        _viewport != Size.zero) {
      final t = _rawDot;
      if (t?.rawLat != null) {
        final world = _proj!.posOfLatLng(t!.rawLat!, t.rawLon!);
        final screen = MatrixUtils.transformPoint(_matrix, world);
        if ((screen - _viewport.center(Offset.zero)).distance > 12) {
          final z = _matrix
              .getMaxScaleOnAxis()
              .clamp(_minScale, _maxScale)
              .toDouble();
          _animateMatrix(
              _compose(zoom: z, bearing: _bearing, worldCenter: world));
        }
      }
    }

    // Train-mode bearing: rotate with the course over ground (1 Hz).
    if (_mode == MapOrientMode.train &&
        !_manualActive &&
        !_gestureActive &&
        widget.trainHeadingDeg != null &&
        widget.trainHeadingDeg != oldWidget.trainHeadingDeg) {
      _animateBearingTo(_thetaForHeadingDeg(widget.trainHeadingDeg!));
    }
  }

  /// World-space rectangle currently visible through the camera (v1.4.5).
  /// The painter uses it to cull the dashed rail + chevrons, which keeps deep
  /// zoom panning smooth (only the on-screen few hundred metres are dashed).
  Rect? _visibleWorldRect() {
    if (_viewport == Size.zero) return null;
    try {
      final inv = Matrix4.zero()..copyInverse(_matrix);
      final w = _viewport.width, h = _viewport.height;
      final corners = [
        MatrixUtils.transformPoint(inv, Offset.zero),
        MatrixUtils.transformPoint(inv, Offset(w, 0)),
        MatrixUtils.transformPoint(inv, Offset(0, h)),
        MatrixUtils.transformPoint(inv, Offset(w, h)),
      ];
      var r = Rect.fromPoints(corners[0], corners[0]);
      for (final c in corners) {
        r = r.expandToInclude(Rect.fromPoints(c, c));
      }
      return r;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final viewScale = _matrix.getMaxScaleOnAxis();
    final hasRaw = _rawDot != null;
    return LayoutBuilder(builder: (context, constraints) {
      final size = constraints.biggest;
      _viewport = size;
      _ensureProjection(size);
      final ripple = _buildRipple();
      return Stack(
        children: [
          // The live map canvas: full-affine camera (pan + pinch + rotate).
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            onDoubleTapDown: _onDoubleTapDown,
            onDoubleTap: _onDoubleTap,
            onLongPressStart: _onLongPressStart,
            child: Transform(
              transform: _matrix,
              child: CustomPaint(
                size: size,
                painter: CorridorPainter(
                  corridor: widget.corridor,
                  trains: widget.trains,
                  stationLabel: widget.stationLabel,
                  viewScale: viewScale,
                  rotateToFit: widget.rotateToFit,
                  proj: _proj,
                  waypoints: widget.waypoints,
                  bearingRad: _bearing,
                  tracks: widget.tracks,
                  visibleWorldRect: _visibleWorldRect(),
                ),
              ),
            ),
          ),
          if (ripple != null) ripple,
          // Orientation compass (top-right, Google-Maps placement).
          Positioned(
            top: 10,
            right: 12,
            child: _OrientButton(
              mode: _mode,
              manual: _manualActive,
              bearingRad: _bearing,
              calibrate: _compassNeedsCalib,
              tooltip: _compassNeedsCalib
                  ? (l?.compassCalibrate ??
                      'Compass accuracy low — move the phone in a figure-8')
                  : _manualActive
                      ? (l?.orientNorth ?? 'North up')
                      : switch (_mode) {
                          MapOrientMode.north => l?.orientNorth ?? 'North up',
                          MapOrientMode.train =>
                            l?.orientTrain ?? 'Train heading up',
                          MapOrientMode.compass =>
                            l?.orientCompass ?? 'Phone compass up',
                        },
              onTap: () {
                if (_manualActive) {
                  _setMode(MapOrientMode.north);
                } else {
                  _cycleMode();
                }
              },
            ),
          ),
          Positioned(
            bottom: 12,
            right: 12,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // v1.4.5: track recorder — red while recording.
                LiquidGlassIconButton(
                  icon: widget.recording
                      ? Icons.stop_circle_outlined
                      : Icons.fiber_manual_record,
                  tooltip: widget.recording
                      ? (l?.stopRecording ?? 'Stop recording')
                      : (l?.recordTrack ?? 'Record track'),
                  iconColor: widget.recording
                      ? CorridorPainter.neonRed
                      : Colors.white70,
                  onTap: widget.onToggleRecording,
                ),
                const SizedBox(height: 10),
                // v1.4.5: saved tracks manager.
                LiquidGlassIconButton(
                  icon: Icons.timeline,
                  tooltip: l?.tracks ?? 'Tracks',
                  iconColor: widget.tracks.isEmpty
                      ? Colors.white70
                      : const Color(0xFF00E5FF),
                  onTap: widget.onManageTracks,
                ),
                const SizedBox(height: 10),
                // Reference points manager (v1.3.8).
                LiquidGlassIconButton(
                  icon: Icons.place,
                  tooltip: l?.refPoints ?? 'Reference points',
                  iconColor: widget.waypoints.isEmpty
                      ? Colors.white70
                      : const Color(0xFFFFC107),
                  onTap: widget.onManageWaypoints,
                ),
                const SizedBox(height: 10),
                if (hasRaw)
                  LiquidGlassIconButton(
                    icon: Icons.my_location,
                    tooltip: l?.locateMe ?? 'Show my position',
                    iconColor: const Color(0xFF2196F3),
                    onTap: _locate,
                  ),
                if (hasRaw) const SizedBox(height: 10),
                LiquidGlassIconButton(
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

/// Orientation button (Google-Maps compass): a rotating needle whenever the
/// map is manually rotated (tap = back to north), otherwise the mode icon.
/// v1.4.6: liquid-glass disc instead of the flat translucent circle, plus an
/// amber ring + figure-8 hint while the magnetometer reports low accuracy.
class _OrientButton extends StatelessWidget {
  final MapOrientMode mode;
  final bool manual;
  final double bearingRad;
  final bool calibrate;
  final String tooltip;
  final VoidCallback onTap;

  const _OrientButton({
    required this.mode,
    required this.manual,
    required this.bearingRad,
    required this.calibrate,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final rotated = manual || bearingRad.abs() > 0.02;
    return Tooltip(
      message: tooltip,
      child: LiquidGlassPanel(
        radius: 21,
        padding: EdgeInsets.zero,
        blur: 10,
        border: calibrate
            ? Border.all(
                color: Colors.amber.withValues(alpha: 0.9), width: 1.6)
            : null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 42,
            height: 42,
            child: Center(
              child: rotated
                  ? CustomPaint(
                      size: const Size(26, 26),
                      painter: _NeedlePainter(rotation: -bearingRad),
                    )
                  : Icon(
                      switch (mode) {
                        MapOrientMode.north => Icons.explore,
                        MapOrientMode.train => Icons.train,
                        MapOrientMode.compass => Icons.navigation,
                      },
                      size: 22,
                      color: switch (mode) {
                        MapOrientMode.north => Colors.white70,
                        MapOrientMode.train => CorridorPainter.neonGreen,
                        MapOrientMode.compass => CorridorPainter.youBlue,
                      },
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compass needle: red half points at map-north on screen (rotation is
/// applied by the painter), gray half the south tip.
class _NeedlePainter extends CustomPainter {
  final double rotation;
  _NeedlePainter({required this.rotation});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2 - 2;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(rotation);
    final north = Path()
      ..moveTo(0, -r)
      ..lineTo(r * 0.42, 0)
      ..lineTo(-r * 0.42, 0)
      ..close();
    final south = Path()
      ..moveTo(0, r)
      ..lineTo(r * 0.42, 0)
      ..lineTo(-r * 0.42, 0)
      ..close();
    canvas.drawPath(north, Paint()..color = CorridorPainter.neonRed);
    canvas.drawPath(south, Paint()..color = Colors.white60);
    canvas.drawCircle(
        Offset.zero,
        2.4,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _NeedlePainter old) =>
      old.rotation != rotation;
}

class _RoundBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color iconColor;
  final VoidCallback? onTap;

  const _RoundBtn({
    required this.icon,
    required this.tooltip,
    required this.iconColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return LiquidGlassIconButton(
      icon: icon,
      tooltip: tooltip,
      iconColor: iconColor,
      onTap: onTap,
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

/// Shortest-path circular interpolation of two angles in degrees.
double _lerpAngleDeg(double a, double b, double t) {
  final d = ((b - a) % 360 + 540) % 360 - 180;
  return (a + d * t + 360) % 360;
}

/// Shortest-path signed difference between two angles in degrees (-180..180).
double _angleDeltaDeg(double a, double b) =>
    ((b - a) % 360 + 540) % 360 - 180;

/// Shortest-path circular interpolation of two angles in radians.
double _lerpRad(double a, double b, double t) {
  var d = (b - a) % (2 * math.pi);
  if (d > math.pi) d -= 2 * math.pi;
  if (d < -math.pi) d += 2 * math.pi;
  return a + d * t;
}

/// Geometric (log-space) zoom interpolation — perceptually linear, like
/// tile-map zoom anims (flutter_map / Mapbox practice).
double _lerpZoom(double from, double to, double t) =>
    math.exp(math.log(from) + (math.log(to) - math.log(from)) * t);

/// Camera parameter triple for the parametric tween. Every matrix this
/// canvas produces (translate · rotate · scale · translate) decomposes
/// exactly into (zoom, bearing, worldCenter), so animating the parameters
/// then recomposing is exact at t=0 and t=1.
class _Cam {
  final double zoom;
  final double bearing;
  final Offset worldCenter;
  const _Cam(this.zoom, this.bearing, this.worldCenter);

  static _Cam fromMatrix(Matrix4 m, Size viewport) {
    final st = m.storage;
    final bearing = math.atan2(st[1], st[0]);
    final zoom = m.getMaxScaleOnAxis();
    var wc = Offset.zero;
    try {
      final inv = Matrix4.zero()..copyInverse(m);
      wc = MatrixUtils.transformPoint(inv, viewport.center(Offset.zero));
    } catch (_) {
      // non-invertible (should never happen): fall back to origin
    }
    return _Cam(zoom, bearing, wc);
  }
}
