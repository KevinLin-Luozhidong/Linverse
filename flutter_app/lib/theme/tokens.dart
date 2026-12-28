import 'package:flutter/material.dart';

typedef GlassPalette = ({
  Color bg,
  Color ink,
  Color ink2,
  Color ink3,
  Color blue,
  Color blueDeep,
  Color line,
  Color card,
  Color bar,
  Color edge,
  Color input,
  Color barShadow,
  Color cardShadow,
  List<Color> glows,
});

/// K1: hidden_files/stage1-k1/baseline-token-env-freeze.md 第二章。
abstract final class Tokens {
  static const GlassPalette light = (
    line: Color.fromRGBO(101, 134, 190, .25),
    card: Color.fromRGBO(255, 255, 255, .55),
    bar: Color.fromRGBO(255, 255, 255, .62),
    edge: Color.fromRGBO(255, 255, 255, .70),
    input: Color.fromRGBO(255, 255, 255, .85),
    barShadow: Color.fromRGBO(31, 64, 140, .10),
    cardShadow: Color.fromRGBO(31, 64, 140, .07),
    glows: [
      Color.fromRGBO(59, 130, 246, .34),
      Color.fromRGBO(139, 92, 246, .30),
      Color.fromRGBO(34, 211, 238, .26),
      Color.fromRGBO(245, 158, 11, .16),
    ],
    bg: Color(0xffeef4ff),
    ink: Color(0xff0f1b2d),
    ink2: Color(0xff5b6b85),
    ink3: Color(0xff8fa0ba),
    blue: Color(0xff3b82f6),
    blueDeep: Color(0xff2563eb),
  );
  static const GlassPalette dark = (
    line: Color.fromRGBO(148, 178, 230, .16),
    card: Color.fromRGBO(16, 27, 49, .55),
    bar: Color.fromRGBO(16, 27, 49, .58),
    edge: Color.fromRGBO(255, 255, 255, .08),
    input: Color.fromRGBO(255, 255, 255, .06),
    barShadow: Color.fromRGBO(0, 0, 0, .35),
    cardShadow: Color.fromRGBO(0, 0, 0, .25),
    glows: [
      Color.fromRGBO(91, 155, 255, .30),
      Color.fromRGBO(139, 92, 246, .26),
      Color.fromRGBO(34, 211, 238, .16),
      Color.fromRGBO(245, 158, 11, .10),
    ],
    bg: Color(0xff0b1426),
    ink: Color(0xffeaf1fb),
    ink2: Color(0xff93a3be),
    ink3: Color(0xff5f7190),
    blue: Color(0xff5b9bff),
    blueDeep: Color(0xff8db6ff),
  );
  static GlassPalette palette(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  static BoxShadow glassShadow(GlassPalette colors, {bool bar = false}) =>
      BoxShadow(
        color: bar ? colors.barShadow : colors.cardShadow,
        offset: Offset(0, bar ? 8 : 4),
        blurRadius: bar ? 32 : 16,
      );

  static const glowLayers = [
    (center: Alignment(-.88, -1.12), radius: 760 / 390, stop: .68),
    (center: Alignment(1.04, -.4), radius: 680 / 390, stop: .68),
    (center: Alignment(-1.08, 1.08), radius: 720 / 390, stop: .68),
    (center: Alignment(.76, 1.16), radius: 560 / 390, stop: .70),
  ];

  static LinearGradient gradient140(List<Color> colors, {bool orb = false}) =>
      LinearGradient(
        begin: const Alignment(-.9056, -1.0792),
        end: orb
            ? const Alignment(1.1773, 1.403)
            : const Alignment(.9056, 1.0792),
        colors: colors,
        stops: orb ? const [0, 38 / 115, 78 / 115, 1] : null,
      );

  static const green = Color(0xff22c55e);
  static const orange = Color(0xfff59e0b);
  static const red = Color(0xffef4444);
  static const radiusSm = 12.0;
  static const radius = 16.0;
  static const radiusPill = 999.0;
  static const spacing = <double>[2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28];
  static const tablet = 768.0;
  static const desktop = 1024.0;
  static const wide = 1440.0;
  static const tabHeight = 64.0;
  static const railWidth = 240.0;
  static const phoneMax = 480.0;
  static const tabletMax = 720.0;
  static const desktopMax = 1180.0;
  static const wideMax = 1480.0;

  static double contentWidth(double width) => switch (width) {
    >= wide => wideMax,
    >= desktop => desktopMax,
    >= tablet => tabletMax,
    _ => phoneMax,
  };
}
