import 'package:flutter/material.dart';

import 'tokens.dart';

abstract final class AppTheme {
  static final light = _build(Brightness.light);
  static final dark = _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final colors = brightness == Brightness.dark ? Tokens.dark : Tokens.light;
    return ThemeData(
      colorScheme: ColorScheme.fromSeed(
        brightness: brightness,
        seedColor: colors.blue,
        primary: colors.blueDeep,
        surface: colors.bg,
        onSurface: colors.ink,
        onSurfaceVariant: colors.ink2,
        outline: colors.ink3,
        error: Tokens.red,
      ),
      scaffoldBackgroundColor: colors.bg,
      navigationBarTheme: const NavigationBarThemeData(height: Tokens.tabHeight),
    );
  }
}
