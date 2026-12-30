import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/routing/app_router.dart';
import 'package:linverse_app/shell/app_shell.dart';
import 'package:linverse_app/tools/tools_home.dart'
    show LineIconName, ToolExpandTransition, ToolPanelIn;

void main() {
  testWidgets('转场 fade-through 不横移重叠', (tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('旧页')),
      ),
    );
    nav.currentState!.push(
      FadeThroughPageRoute(builder: (_) => const Scaffold(body: Text('新页'))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    final opacities = tester
        .widgetList<Opacity>(find.byType(Opacity))
        .map((w) => w.opacity)
        .toList();
    // 中间帧至多一页明显可见（>0.05），不并排重叠
    expect(opacities.where((o) => o > .05).length, lessThanOrEqualTo(1));
    await tester.pumpAndSettle();
    expect(find.text('新页'), findsOneWidget);
  });

  testWidgets('点卡渐渐放大：窗口与内容同步慢慢长满，返回缩回', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('工具首页')),
      ),
    );
    const source = Rect.fromLTWH(20, 105, 266, 300);
    nav.currentState!.push(
      CardExpandPageRoute(
        data: const ToolExpandTransition(
          source: source,
          id: 'mistakes',
          name: '错题本',
          desc: '拍照收录错题',
          icon: LineIconName.notebook,
          gradient: [Color(0xff3b82f6), Color(0xff60a5fa)],
          count: '3 道错题',
        ),
        builder: (_) => const Scaffold(body: Text('错题页')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final window = find.byKey(const ValueKey('tool-expand-window'));
    expect(window, findsOneWidget);
    expect(tester.getRect(window).width, closeTo(source.width, 6));
    double contentScale() => tester
        .widgetList<Transform>(
          find.ancestor(of: find.text('错题页'), matching: find.byType(Transform)),
        )
        .map((w) => w.transform.storage[0])
        .reduce((a, b) => a < b ? a : b);
    final startScale = contentScale();
    expect(startScale, closeTo(266 / 390, .01));
    // 累计 175ms（700ms 的 25%）：慢起，只长了一小截，没冲过半
    await tester.pump(const Duration(milliseconds: 159));
    final quarter = tester.getRect(window);
    expect(quarter.width, greaterThan(source.width));
    expect(quarter.width, lessThan((source.width + 390) / 2));
    expect(contentScale(), greaterThan(startScale));
    // 累计 350ms（50%）：长到约一半，内容同步放大
    await tester.pump(const Duration(milliseconds: 175));
    final half = tester.getRect(window);
    expect(half.width, greaterThan(quarter.width));
    expect(half.width, closeTo((source.width + 390) / 2, 12));
    expect(contentScale(), greaterThan(.8));
    // 长满全屏
    await tester.pumpAndSettle();
    expect(find.text('错题页'), findsOneWidget);
    expect(tester.getRect(window), const Rect.fromLTWH(0, 0, 390, 844));
    // 返回：缩回卡片方向，中途窗口变小
    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 290));
    final shrinking = tester.getRect(window);
    expect(shrinking.width, lessThan(390));
    expect(shrinking.width, greaterThan(source.width));
    await tester.pumpAndSettle();
    expect(find.text('工具首页'), findsOneWidget);
    expect(find.text('错题页'), findsNothing);
  });

  testWidgets('panelIn 原站数值：280ms 右移 28px 淡入', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: ToolPanelIn(child: Text('面板'))),
      ),
    );
    await tester.pump();
    var opacity = tester.widget<Opacity>(
      find.ancestor(of: find.text('面板'), matching: find.byType(Opacity)),
    );
    expect(opacity.opacity, 0);
    await tester.pump(const Duration(milliseconds: 140));
    opacity = tester.widget<Opacity>(
      find.ancestor(of: find.text('面板'), matching: find.byType(Opacity)),
    );
    expect(opacity.opacity, greaterThan(0.5));
    expect(opacity.opacity, lessThan(1));
    final transform = tester.widget<Transform>(
      find.ancestor(of: find.text('面板'), matching: find.byType(Transform)),
    );
    final dx = transform.transform.getTranslation().x;
    expect(dx, greaterThan(0));
    expect(dx, lessThan(28));
    await tester.pump(const Duration(milliseconds: 160));
    opacity = tester.widget<Opacity>(
      find.ancestor(of: find.text('面板'), matching: find.byType(Opacity)),
    );
    expect(opacity.opacity, 1);
  });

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
