import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/theme/tokens.dart';

void main() {
  test('K1 深浅颜色与玻璃层', () {
    // 基础色（原站 --bg/--ink/--blue 等）
    expect(
      (
        Tokens.light.bg,
        Tokens.light.ink,
        Tokens.light.ink2,
        Tokens.light.ink3,
        Tokens.light.blue,
        Tokens.light.blueDeep,
      ),
      const (
        Color(0xffeef4ff),
        Color(0xff0f1b2d),
        Color(0xff5b6b85),
        Color(0xff8fa0ba),
        Color(0xff3b82f6),
        Color(0xff2563eb),
      ),
    );
    expect(
      (
        Tokens.dark.bg,
        Tokens.dark.ink,
        Tokens.dark.ink2,
        Tokens.dark.ink3,
        Tokens.dark.blue,
        Tokens.dark.blueDeep,
      ),
      const (
        Color(0xff0b1426),
        Color(0xffeaf1fb),
        Color(0xff93a3be),
        Color(0xff5f7190),
        Color(0xff5b9bff),
        Color(0xff8db6ff),
      ),
    );
    // 玻璃层 G1/G2/G3 与光晕（原站 --line/--card/--bar/--edge/--input）
    expect(
      (
        Tokens.light.line,
        Tokens.light.card,
        Tokens.light.bar,
        Tokens.light.edge,
        Tokens.light.input,
      ),
      const (
        Color.fromRGBO(101, 134, 190, .25),
        Color.fromRGBO(255, 255, 255, .55),
        Color.fromRGBO(255, 255, 255, .62),
        Color.fromRGBO(255, 255, 255, .70),
        Color.fromRGBO(255, 255, 255, .85),
      ),
    );
    expect(
      (
        Tokens.dark.line,
        Tokens.dark.card,
        Tokens.dark.bar,
        Tokens.dark.edge,
        Tokens.dark.input,
      ),
      const (
        Color.fromRGBO(148, 178, 230, .16),
        Color.fromRGBO(16, 27, 49, .55),
        Color.fromRGBO(16, 27, 49, .58),
        Color.fromRGBO(255, 255, 255, .08),
        Color.fromRGBO(255, 255, 255, .06),
      ),
    );
    expect(Tokens.light.glows, hasLength(4));
    expect(Tokens.dark.glows, hasLength(4));
    expect(
      [Tokens.green, Tokens.orange, Tokens.red],
      const [Color(0xff22c55e), Color(0xfff59e0b), Color(0xffef4444)],
    );
  });

  test('K1 间距、尺寸和临界宽度', () {
    expect([Tokens.radiusSm, Tokens.radius, Tokens.radiusPill], [12, 16, 999]);
    expect(Tokens.spacing, [2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 24, 28]);
    expect([Tokens.tabHeight, Tokens.railWidth], [64, 240]);
    expect([Tokens.tablet, Tokens.desktop, Tokens.wide], [768, 1024, 1440]);
    expect(<double>[767, 768, 1024, 1440].map(Tokens.contentWidth), [
      480,
      720,
      1180,
      1480,
    ]);
  });
}
