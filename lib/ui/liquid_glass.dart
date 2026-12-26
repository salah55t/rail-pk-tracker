// ignore_for_file: deprecated_member_use

/// Liquid-glass design system (v1.4.6) — frosted, tinted, specular-edged
/// surfaces for the overlays floating above the map, in the spirit of the
/// "liquid glass" look the user asked for (the GitHub reference is a React/
/// WebGL library, so the effect is re-implemented natively here):
///
///   - a [BackdropFilter] samples whatever is BEHIND the shape (the live
///     map, sheets, dialogs) and frosts it, so the glass feels like real
///     translucent material instead of a flat colored box;
///   - a layered fill (white/tint gradient) + a rim light + a specular
///     highlight along the top edge give the glass its depth;
///   - a soft outer shadow lifts the panel off the canvas.
///
/// Everything is pure Flutter (no new packages), so it renders identically
/// on every device the app supports and CI stays green. Cost model: the
/// unit of cost is the blurred AREA, not the widget — all uses are small
/// overlays (panels, chips, round buttons, sheets, dialogs), never the
/// whole canvas.
library;

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

/// Global glass-FX switch (v1.4.7): when false every glass host renders the
/// same geometry with a plain translucent fill — NO BackdropFilter blur
/// pass. Set once at boot from the persisted setting AND the crash-loop
/// watchdog (main.dart) so a weak GPU can never keep the app from opening.
/// Also toggled live from Settings for low-end devices.
class LiquidGlassFX {
  static bool enabled = true;
}

/// Frosted backdrop: wraps [child] in a BackdropFilter when the FX are on
/// and [sigma] > 0, otherwise returns the child unchanged (no blur pass).
Widget _frost(double sigma, Widget child) {
  if (!LiquidGlassFX.enabled || sigma <= 0) return child;
  return BackdropFilter(
    filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
    child: child,
  );
}

/// One reusable glass shape: frosted backdrop + tinted fill + rim light +
/// specular top edge. The tint colors the glass ([CorridorPainter.neonGreen]
/// for map chrome, red for the REC chip, amber for warnings...).
class LiquidGlassPanel extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color tint;

  /// Frosted blur sigma applied to the backdrop (0 disables the blur pass —
  /// used on screens with nothing interesting behind, where the gradient
  /// alone reads as glass).
  final double blur;

  /// Fill strength of the tint gradient (0..1).
  final double fillOpacity;

  final Border? border;
  final List<BoxShadow>? shadows;

  const LiquidGlassPanel({
    super.key,
    required this.child,
    this.radius = 14,
    this.padding = const EdgeInsets.all(12),
    this.tint = Colors.white,
    this.blur = 14,
    this.fillOpacity = 1.0,
    this.border,
    this.shadows,
  });

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final body = ClipRRect(
      borderRadius: r,
      child: _frost(
        blur,
        _GlassFill(
          radius: radius,
          tint: tint,
          fillOpacity: fillOpacity,
          border: border,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: shadows ??
            [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
      ),
      child: body,
    );
  }
}

/// The glass material itself: tinted translucent fill + rim + specular.
/// Kept public so non-blurred hosts (sheets, dialogs with their own clip)
/// can reuse it without a second BackdropFilter.
class _GlassFill extends StatelessWidget {
  final Widget child;
  final double radius;
  final Color tint;
  final double fillOpacity;
  final Border? border;

  const _GlassFill({
    required this.child,
    required this.radius,
    required this.tint,
    required this.fillOpacity,
    this.border,
  });

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final a = fillOpacity.clamp(0.0, 1.0).toDouble();
    return Container(
      decoration: BoxDecoration(
        borderRadius: r,
        // Base tint: dark glass over the map (readability first), brightened
        // toward the top-left like real glass catching light.
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            tint.withValues(alpha: (0.34 * a).clamp(0.0, 1.0).toDouble()),
            tint.withValues(alpha: (0.10 * a).clamp(0.0, 1.0).toDouble()),
          ],
        ),
        color: Colors.black.withValues(alpha: 0.42 * a),
      ),
      child: Stack(
        children: [
          // Rim light: brighter on the top/left, fainter at the bottom —
          // the edge that makes glass read as glass.
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: r,
                  border: border ??
                      Border.all(
                        color: Colors.white.withValues(alpha: 0.20 * a),
                        width: 1,
                      ),
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Colors.white.withValues(alpha: 0.30 * a),
                      Colors.white.withValues(alpha: 0.02 * a),
                      Colors.white.withValues(alpha: 0.14 * a),
                    ],
                    stops: const [0.0, 0.55, 1.0],
                  ),
                ),
                child: const SizedBox.shrink(),
              ),
            ),
          ),
          // Specular highlight along the top edge.
          Align(
            alignment: Alignment.topCenter,
            child: Container(
              height: 1,
              margin: EdgeInsets.fromLTRB(radius * 0.55, 0, radius * 0.55, 0),
              decoration: BoxDecoration(
                gradient: LinearGradient(colors: [
                  Colors.white.withValues(alpha: 0),
                  Colors.white.withValues(alpha: 0.55 * a),
                  Colors.white.withValues(alpha: 0),
                ]),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

/// Round glass action button (map chrome: recorder, tracks, pins, locate,
/// full view, compass). Press feedback = scale + brighter fill.
class LiquidGlassIconButton extends StatefulWidget {
  final IconData icon;
  final String? tooltip;
  final Color iconColor;
  final VoidCallback? onTap;
  final double size;

  /// Optional badge ring (e.g. amber when the compass needs calibration).
  final Color? ringColor;

  const LiquidGlassIconButton({
    super.key,
    required this.icon,
    this.tooltip,
    required this.iconColor,
    this.onTap,
    this.size = 42,
    this.ringColor,
  });

  @override
  State<LiquidGlassIconButton> createState() => _LiquidGlassIconButtonState();
}

class _LiquidGlassIconButtonState extends State<LiquidGlassIconButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final btn = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap == null
          ? null
          : (_) => setState(() => _down = true),
      onTapCancel: widget.onTap == null
          ? null
          : () => setState(() => _down = false),
      onTapUp: widget.onTap == null
          ? null
          : (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.92 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: AnimatedOpacity(
          opacity: widget.onTap == null ? 0.45 : 1.0,
          duration: const Duration(milliseconds: 110),
          child: ClipOval(
            child: _frost(
              10,
              Container(
                width: widget.size,
                height: widget.size,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Colors.white
                          .withValues(alpha: _down ? 0.22 : 0.14),
                      Colors.white.withValues(alpha: 0.04),
                    ],
                  ),
                  color: Colors.black.withValues(alpha: 0.35),
                  shape: BoxShape.circle,
                ),
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // Rim.
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: (widget.ringColor ??
                                    Colors.white)
                                .withValues(alpha: widget.ringColor == null
                                ? 0.20
                                : 0.75),
                            width: widget.ringColor == null ? 1 : 1.4,
                          ),
                        ),
                      ),
                    ),
                    Icon(widget.icon,
                        size: widget.size * 0.48, color: widget.iconColor),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.tooltip == null) return btn;
    return Tooltip(message: widget.tooltip!, child: btn);
  }
}

/// Pill-shaped glass chip (REC chip, status-strip toggle...).
class LiquidGlassPill extends StatelessWidget {
  final Widget child;
  final Color tint;
  final VoidCallback? onTap;
  final double radius;
  final EdgeInsetsGeometry padding;

  const LiquidGlassPill({
    super.key,
    required this.child,
    this.tint = Colors.white,
    this.onTap,
    this.radius = 20,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
  });

  @override
  Widget build(BuildContext context) {
    final body = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: _frost(
        12,
        _GlassFill(
          radius: radius,
          tint: tint,
          fillOpacity: 1.0,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
    if (onTap == null) return body;
    return GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: body);
  }
}

/// A full modal bottom sheet in glass: the whole sheet frosts the map
/// behind it. Used by the tracks / reference-points management sheets.
class LiquidGlassSheet extends StatelessWidget {
  final Widget child;
  final double topRadius;

  const LiquidGlassSheet({super.key, required this.child, this.topRadius = 16});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.vertical(top: Radius.circular(topRadius)),
      child: _frost(
        20,
        _GlassFill(
          radius: topRadius,
          tint: const Color(0xFF0A0F0A),
          fillOpacity: 1.0,
          child: Container(
            color: Colors.black.withValues(alpha: 0.45),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// A centered dialog in glass. Use with `showDialog(..., builder: (_) =>
/// Center(child: LiquidGlassDialog(child: ...)))` or wrap an AlertDialog
/// body. Content column keeps its own constraints.
class LiquidGlassDialog extends StatelessWidget {
  final Widget child;
  final Color tint;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double maxWidth;

  const LiquidGlassDialog({
    super.key,
    required this.child,
    this.tint = const Color(0xFF101610),
    this.radius = 14,
    this.padding = const EdgeInsets.all(18),
    this.maxWidth = 340,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: _frost(
        18,
        _GlassFill(
          radius: radius,
          tint: tint,
          fillOpacity: 1.0,
          child: Container(
            width: maxWidth,
            constraints: const BoxConstraints(maxWidth: 340),
            color: Colors.black.withValues(alpha: 0.35),
            child: Padding(padding: padding, child: child),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// v1.4.9 — glass dropdown
//
// Every dropdown in the app gets the liquid-glass treatment:
//   closed  → a frosted glass bar (LiquidGlassPanel) with the selected
//             value and a rotating chevron;
//   open    → a real frosted menu (BackdropFilter over a soft dim barrier)
//             anchored to the field via a LayerLink, popping as its own
//             route so the Android back button and outside taps both
//             dismiss it cleanly.
// Pure Flutter, RTL/LTR aware (AlignmentDirectional anchors), no new
// packages. Long lists scroll inside a max-height window.
// ---------------------------------------------------------------------------

/// One selectable row of a [GlassDropdown].
class GlassDropdownItem<T> {
  const GlassDropdownItem({required this.value, required this.child});
  final T value;
  final Widget child;
}

/// Internal pop-result wrapper: distinguishes "user picked X" from "menu
/// dismissed without a pick" (outside tap / back button → null result).
class _GlassDropdownPicked<T> {
  const _GlassDropdownPicked(this.value);
  final T value;
}

class GlassDropdown<T> extends StatefulWidget {
  const GlassDropdown({
    super.key,
    required this.items,
    required this.onChanged,
    this.value,
    this.prefixIcon,
    this.hint,
  });

  final List<GlassDropdownItem<T>> items;
  final ValueChanged<T?> onChanged;
  final T? value;
  final IconData? prefixIcon;
  final String? hint;

  @override
  State<GlassDropdown<T>> createState() => _GlassDropdownState<T>();
}

class _GlassDropdownState<T> extends State<GlassDropdown<T>> {
  final LayerLink _link = LayerLink();
  bool _open = false;

  void _openMenu() {
    if (_open) return;
    _open = true;
    if (mounted) setState(() {});
    // Field width — the menu matches the field it belongs to.
    final box = context.findRenderObject() as RenderBox?;
    final width = box?.size.width ?? 240.0;
    Navigator.of(context, rootNavigator: true)
        .push<Object?>(PageRouteBuilder<Object?>(
      opaque: false,
      barrierDismissible: true,
      barrierColor: Colors.black38,
      barrierLabel: 'glass-dropdown-dismiss',
      transitionDuration: const Duration(milliseconds: 150),
      reverseTransitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (ctx, anim, __) => FadeTransition(
        opacity: anim,
        child: _GlassDropdownMenu<T>(
          link: _link,
          width: width,
          items: widget.items,
          value: widget.value,
          onSelect: (v) => Navigator.of(ctx).pop(_GlassDropdownPicked<T>(v)),
        ),
      ),
    )).whenComplete(() {
      // Every pop path (selection, outside tap, back button) resets the
      // chevron; the picked value is forwarded below when present.
      _open = false;
      if (mounted) setState(() {});
    }).then((result) {
      if (result is _GlassDropdownPicked<T>) widget.onChanged(result.value);
    });
  }

  @override
  Widget build(BuildContext context) {
    final idx = widget.items.indexWhere((it) => it.value == widget.value);
    final Widget label = idx >= 0
        ? widget.items[idx].child
        : Text(widget.hint ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.grey.shade500, fontSize: 14));
    return CompositedTransformTarget(
      link: _link,
      child: LiquidGlassPanel(
        radius: 12,
        blur: 12,
        tint: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        shadows: const [],
        border: Border.all(
            color: Colors.white.withValues(alpha: _open ? 0.45 : 0.20),
            width: 1),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _openMenu,
          child: SizedBox(
            width: double.infinity,
            child: Row(children: [
              if (widget.prefixIcon != null) ...[
                Icon(widget.prefixIcon, size: 18, color: Colors.white54),
                const SizedBox(width: 10),
              ],
              Expanded(child: label),
              AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: const Duration(milliseconds: 160),
                child: const Icon(Icons.keyboard_arrow_down,
                    size: 22, color: Color(0xFF00E676)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The open menu route page: a frosted glass list anchored under the field.
class _GlassDropdownMenu<T> extends StatelessWidget {
  const _GlassDropdownMenu({
    required this.link,
    required this.width,
    required this.items,
    required this.value,
    required this.onSelect,
  });

  final LayerLink link;
  final double width;
  final List<GlassDropdownItem<T>> items;
  final T? value;
  final void Function(T) onSelect;

  @override
  Widget build(BuildContext context) {
    // CompositedTransformFollower takes physical Alignment only — resolve
    // the directional "start" anchor manually so the menu aligns to the
    // field's leading edge in both LTR and RTL (Arabic) layouts.
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final targetAnchor = rtl ? Alignment.bottomRight : Alignment.bottomLeft;
    final followerAnchor = rtl ? Alignment.topRight : Alignment.topLeft;
    return Stack(children: [
      CompositedTransformFollower(
        link: link,
        targetAnchor: targetAnchor,
        followerAnchor: followerAnchor,
        offset: const Offset(0, 6),
        showWhenUnlinked: false,
        child: Material(
          type: MaterialType.transparency,
          child: LiquidGlassPanel(
            radius: 14,
            blur: 18,
            tint: const Color(0xFF0A0F0A),
            shadows: const [],
            padding: EdgeInsets.zero,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  minWidth: width < 220 ? 220 : width, maxHeight: 286),
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: items.length,
                itemBuilder: (ctx, i) {
                  final it = items[i];
                  final sel = it.value == value;
                  return InkWell(
                    onTap: () => onSelect(it.value),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 11),
                      child: Row(children: [
                        Expanded(child: it.child),
                        if (sel)
                          const Icon(Icons.check_rounded,
                              size: 18, color: Color(0xFF00E676)),
                      ]),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}
