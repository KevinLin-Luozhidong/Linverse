import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/routing/app_router.dart';
import 'package:linverse_app/shell/app_shell.dart';

void main() {
  test('tab 参数解析', () {
    expect(parseTab(null), AppTab.assistant);
    expect(parseTab('assistant'), AppTab.assistant);
    expect(parseTab('unknown'), AppTab.assistant);
    expect(parseTab('tools'), AppTab.tools);
    expect(parseTab('me'), AppTab.me);
    expect(parseTab('diagnosis'), AppTab.tools);
  });

  const links = {
    '/?tab=tools&view=settings': '学习工具',
    '/?tab=me': '个人中心',
    '/?tab=diagnosis': '查漏补缺',
    '/unknown': 'AI助手',
    '/?tab=invalid': 'AI助手',
  };
  for (final entry in links.entries) {
    testWidgets('深链 ${entry.key}', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          initialRoute: entry.key,
          onGenerateInitialRoutes: AppRouter.initialRoutes,
          onGenerateRoute: AppRouter.generate,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump(const Duration(milliseconds: 300));
      // 原站文案：助手「随时问问题」、工具首页副题、查漏补缺未接入空态、
      // 个人中心横幅（与底栏同名，多份）
      final title = switch (entry.value) {
        'AI助手' => '随时问问题',
        '学习工具' => '左右滑动选一个工具，点开直接进',
        '查漏补缺' => '题库还没入库，稍后再来',
        _ => '个人中心',
      };
      expect(find.text(title), findsWidgets);
      if (entry.value == '查漏补缺') {
        await tester.tap(find.bySemanticsLabel('返回选择工具'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
      }
    });
  }
}
