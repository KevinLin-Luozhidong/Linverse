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
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      dialogTheme: const DialogThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      navigationRailTheme: const NavigationRailThemeData(
        backgroundColor: Colors.transparent,
      ),
      fontFamily: 'NotoSansSC',
      // 缺字回退链（子集见 assets/fonts/build_subset.py）：
      // IPA 音标/ℂℕℚℝℤ 走 NotoSansIPA，∁⌫ 等符号走 LinverseSymbols，
      // 再没有的（emoji/生僻字）走系统 Roboto/emoji。
      fontFamilyFallback: const ['NotoSansIPA', 'LinverseSymbols', 'Roboto'],
      // 原站 .tabbar/.tab：64 高、玻璃底、无选中药丸，选中蓝+600，未选 ink3，11px
      navigationBarTheme: NavigationBarThemeData(
        height: Tokens.tabHeight,
        // 底色由 GlassBar(G1 blur+saturate+高光+noise) 提供，这里透明
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        indicatorColor: Colors.transparent,
        elevation: 0,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 22,
            color: states.contains(WidgetState.selected)
                ? colors.blue
                : colors.ink3,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontSize: 11,
            color: states.contains(WidgetState.selected)
                ? colors.blue
                : colors.ink3,
            fontWeight: states.contains(WidgetState.selected)
                ? FontWeight.w700
                : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}
