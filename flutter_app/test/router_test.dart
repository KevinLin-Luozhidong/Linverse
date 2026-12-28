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
      await tester.pumpAndSettle();
      final title = switch (entry.value) {
        'AI助手' => '今天想学点什么？',
        '学习工具' => '我的学习工具',
        '查漏补缺' => '查漏补缺服务尚未接入',
        _ => '${entry.value}占位页',
      };
      expect(find.text(title), findsOneWidget);
      if (entry.value == '查漏补缺') {
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('我的学习工具'), findsOneWidget);
      }
    });
  }
}
