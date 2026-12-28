import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';

void main() {
  for (final width in [390.0, 1023.0, 1024.0]) {
    testWidgets('三栏切换与二级返回：宽 $width', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const LinverseApp());
      expect(
        find.byType(width < 1024 ? NavigationBar : NavigationRail),
        findsOneWidget,
      );
      expect(find.text('今天想学点什么？'), findsOneWidget);
      for (final label in ['学习工具', '个人中心', 'AI助手']) {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(
          find.text(switch (label) {
            'AI助手' => '今天想学点什么？',
            '学习工具' => '我的学习工具',
            _ => '个人中心服务尚未接入',
          }),
          findsOneWidget,
        );
        if (label == '学习工具') {
          await tester.tap(find.text('查漏补缺'));
          await tester.pumpAndSettle();
          expect(find.text('查漏补缺服务尚未接入'), findsOneWidget);
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();
          expect(find.text('我的学习工具'), findsOneWidget);
        }
      }
    });
  }
}
