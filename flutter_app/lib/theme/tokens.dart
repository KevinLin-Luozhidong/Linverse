import 'package:flutter/material.dart';

/// K1: hidden_files/stage1-k1/baseline-token-env-freeze.md 第二章。
abstract final class Tokens {
  static const light = (
    bg: Color(0xffeef4ff),
    ink: Color(0xff0f1b2d),
    ink2: Color(0xff5b6b85),
    ink3: Color(0xff8fa0ba),
    blue: Color(0xff3b82f6),
    blueDeep: Color(0xff2563eb),
  );
  static const dark = (
    bg: Color(0xff0b1426),
    ink: Color(0xffeaf1fb),
    ink2: Color(0xff93a3be),
    ink3: Color(0xff5f7190),
    blue: Color(0xff5b9bff),
    blueDeep: Color(0xff8db6ff),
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
