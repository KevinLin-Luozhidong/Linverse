import 'package:flutter/material.dart';

/// 原站按下缩放：.cam-btn/.send-btn/.math-toggle scale(.88)、
/// .model-pill scale(.95)、.w-chip scale(.97)、.brief-strip scale(.98)、
/// .tab scale(.92)；transition transform .15s cubic-bezier(0.32,0.72,0,1)。
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.scale, required this.child});

  final double scale;
  final Widget child;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool down = false;

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => setState(() => down = true),
        onPointerUp: (_) => setState(() => down = false),
        onPointerCancel: (_) => setState(() => down = false),
        child: AnimatedScale(
          scale: down ? widget.scale : 1,
          duration: const Duration(milliseconds: 150),
          curve: const Cubic(0.32, 0.72, 0, 1),
          child: widget.child,
        ),
      );
}
