import 'package:flutter/material.dart';

import 'glass.dart';

class GlassInput extends StatelessWidget {
  const GlassInput({
    super.key,
    required this.borderRadius,
    required this.child,
    this.borderColor,
  });

  final BorderRadius borderRadius;
  final Widget child;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    child: Builder(
      builder: (context) => DecoratedBox(
        decoration: glassInputDecoration(
          context,
          focused: Focus.of(context).hasFocus,
          borderRadius: borderRadius,
          borderColor: borderColor,
        ),
        child: Stack(
          children: [
            child,
            Positioned.fill(
              child: ClipRRect(
                borderRadius: borderRadius,
                child: const Align(
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    width: double.infinity,
                    child: GlassInputInset(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
