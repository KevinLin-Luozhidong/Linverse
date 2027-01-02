import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/theme/glow_follow.dart';

final _layer = find.byKey(const ValueKey('glow-follow-layer'));
const _duration = Duration(milliseconds: 250);

Future<void> _pumpCard(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  bool disableAnimations = false,
  Widget child = const SizedBox.shrink(),
}) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData(brightness: brightness),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: Center(
        child: GlowFollow(
          child: SizedBox(width: 320, height: 200, child: child),
        ),
      ),
    ),
  ),
);

double _opacity(WidgetTester tester) => tester
    .widget<FadeTransition>(
      find.descendant(of: _layer, matching: find.byType(FadeTransition)),
    )
    .opacity
    .value;

Future<TestGesture> _enter(
  WidgetTester tester, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  final pointer = await tester.createGesture(kind: kind);
  await pointer.addPointer(location: Offset.zero);
  addTearDown(pointer.removePointer);
  await pointer.moveTo(tester.getCenter(_layer));
  await tester.pump();
  return pointer;
}

void main() {
  testWidgets('mouse fades in and moves the glow without rebuilding the card', (
    tester,
  ) async {
    var builds = 0;
    await _pumpCard(
      tester,
      child: Builder(
        builder: (context) {
          builds++;
          return const SizedBox.shrink();
        },
      ),
    );
    expect(tester.getSize(_layer), const Size(320, 200));
    expect(_opacity(tester), 0);
    final mouse = await _enter(tester);
    await tester.pump(const Duration(milliseconds: 80));
    expect(_opacity(tester), inExclusiveRange(0, 1));
    await mouse.moveTo(tester.getTopLeft(_layer) + const Offset(72, 56));
    await tester.pump(_duration);
    expect(_opacity(tester), 1);
    final glow = find.descendant(
      of: _layer,
      matching: find.byType(CustomPaint),
    );
    expect(
      tester.renderObject(glow),
      paints..circle(x: 72, y: 56, radius: 120),
    );
    expect(builds, 1);
  });

  testWidgets('touch drag never shows the glow', (tester) async {
    await _pumpCard(tester);
    final touch = await tester.startGesture(tester.getCenter(_layer));
    await touch.moveBy(const Offset(60, 20));
    await tester.pumpAndSettle();
    expect(_opacity(tester), 0);
    await touch.up();
    await tester.pump(_duration);
    expect(_opacity(tester), 0);
  });

  testWidgets('stylus hover does not show the glow', (tester) async {
    await _pumpCard(tester);
    await _enter(tester, kind: PointerDeviceKind.stylus);
    await tester.pump(_duration);
    expect(_opacity(tester), 0);
  });

  testWidgets('mouse exit fades out within 250 ms', (tester) async {
    await _pumpCard(tester);
    final mouse = await _enter(tester);
    await tester.pump(_duration);
    expect(_opacity(tester), 1);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_opacity(tester), inExclusiveRange(0, 1));
    await tester.pump(const Duration(milliseconds: 150));
    expect(_opacity(tester), 0);
  });

  testWidgets('disabled animations bypass the layer and mouse region', (
    tester,
  ) async {
    await _pumpCard(tester, disableAnimations: true);
    expect(_layer, findsNothing);
    expect(
      find.descendant(
        of: find.byType(GlowFollow),
        matching: find.byType(MouseRegion),
      ),
      findsNothing,
    );
    expect(tester.getSize(find.byType(GlowFollow)), const Size(320, 200));
  });

  testWidgets('mouse click reaches the child through the visible glow', (
    tester,
  ) async {
    var taps = 0;
    await _pumpCard(
      tester,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
      ),
    );
    final mouse = await _enter(tester);
    await tester.pump(_duration);
    expect(_opacity(tester), greaterThan(0));
    await mouse.down(tester.getCenter(_layer));
    await mouse.up();
    await tester.pump();
    expect(taps, 1);
  });

  for (final brightness in Brightness.values) {
    testWidgets('$brightness paints the expected peak alpha on hover', (
      tester,
    ) async {
      await _pumpCard(tester, brightness: brightness);
      await _enter(tester);
      await tester.pump(_duration);
      expect(tester.takeException(), isNull);
      expect(_opacity(tester), greaterThan(0));
      final boundary = tester.renderObject<RenderRepaintBoundary>(_layer);
      final alpha = await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final pixels = await image.toByteData();
          final center = (image.height ~/ 2) * image.width + image.width ~/ 2;
          return pixels!.getUint8(center * 4 + 3) / 255;
        } finally {
          image.dispose();
        }
      });
      expect(alpha, closeTo(brightness == Brightness.dark ? .18 : .12, .01));
    });
  }
}
