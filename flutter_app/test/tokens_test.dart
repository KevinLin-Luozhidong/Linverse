import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/theme/tokens.dart';

void main() {
  test('K1 深浅颜色', () {
    expect(Tokens.light, const (
      bg: Color(0xffeef4ff), ink: Color(0xff0f1b2d), ink2: Color(0xff5b6b85),
      ink3: Color(0xff8fa0ba), blue: Color(0xff3b82f6), blueDeep: Color(0xff2563eb),
    ));
    expect(Tokens.dark, const (
      bg: Color(0xff0b1426), ink: Color(0xffeaf1fb), ink2: Color(0xff93a3be),
      ink3: Color(0xff5f7190), blue: Color(0xff5b9bff), blueDeep: Color(0xff8db6ff),
    ));
    expect([Tokens.green, Tokens.orange, Tokens.red], const [
      Color(0xff22c55e), Color(0xfff59e0b), Color(0xffef4444),
    ]);
  });

  test('K1 间距、尺寸和临界宽度', () {
    expect([Tokens.radiusSm, Tokens.radius, Tokens.radiusPill], [12, 16, 999]);
    expect(Tokens.spacing, [2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28]);
    expect([Tokens.tabHeight, Tokens.railWidth], [64, 240]);
    expect([Tokens.tablet, Tokens.desktop, Tokens.wide], [768, 1024, 1440]);
    expect(<double>[767, 768, 1024, 1440].map(Tokens.contentWidth), [480, 720, 1180, 1480]);
  });
}
