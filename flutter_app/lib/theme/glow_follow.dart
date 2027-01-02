import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'tokens.dart';

class GlowFollow extends StatelessWidget {
  const GlowFollow({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(16)),
  });

  final Widget child;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return _MouseGlow(borderRadius: borderRadius, child: child);
  }
}

class _MouseGlow extends StatefulWidget {
  const _MouseGlow({required this.borderRadius, required this.child});

  final BorderRadius borderRadius;
  final Widget child;

  @override
  State<_MouseGlow> createState() => _MouseGlowState();
}

class _MouseGlowState extends State<_MouseGlow>
    with SingleTickerProviderStateMixin {
  final _position = ValueNotifier(Offset.zero);
  late final _opacity = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 200),
  );

  @override
  void dispose() {
    _opacity.dispose();
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = Tokens.palette(context).blue
        .withValues(alpha: dark ? .18 : .12);
    return MouseRegion(
      onEnter: (event) {
        if (event.kind != ui.PointerDeviceKind.mouse) return;
        _position.value = event.localPosition;
        _opacity.forward();
      },
      onHover: (event) {
        if (event.kind == ui.PointerDeviceKind.mouse) {
          _position.value = event.localPosition;
        }
      },
      onExit: (event) {
        if (event.kind == ui.PointerDeviceKind.mouse) _opacity.reverse();
      },
      child: Stack(
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                key: const ValueKey('glow-follow-layer'),
                child: ClipRRect(
                  borderRadius: widget.borderRadius,
                  child: FadeTransition(
                    opacity: _opacity,
                    child: CustomPaint(painter: _GlowPainter(_position, color)),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GlowPainter extends CustomPainter {
  _GlowPainter(this.position, this.color) : super(repaint: position);

  final ValueNotifier<Offset> position;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = position.value;
    final radius = ui.clampDouble(size.shortestSide * .55, 120, 260);
    final paint = Paint()
      ..shader = ui.Gradient.radial(center, radius, [
        color,
        color.withValues(alpha: 0),
      ]);
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) =>
      position != oldDelegate.position || color != oldDelegate.color;
}
