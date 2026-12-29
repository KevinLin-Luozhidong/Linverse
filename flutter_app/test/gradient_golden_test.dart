import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/theme/glass.dart';

void main() {
  testWidgets('背景渐变光晕 golden', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(body: GlassBackground()),
      ),
    );
    await expectLater(
      find.byType(GlassBackground),
      matchesGoldenFile('goldens/gradient-bg.png'),
    );
  });
}
