import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/routing/app_router.dart';
import 'package:linverse_app/shell/app_shell.dart';
import 'package:linverse_app/tools/tools_home.dart'
    show LineIconName, ToolExpandTransition;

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

  testWidgets('卡片放大重做：340ms 窗口放大、目标页同步显现不拉伸', (tester) async {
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
    const source = Rect.fromLTWH(20, 120, 266, 300);
    nav.currentState!.push(
      CardExpandPageRoute(
        data: const ToolExpandTransition(
          source: source,
          id: 'mistakes',
          name: '错题本',
          desc: '拍照收录错题',
          icon: LineIconName.notebook,
          gradient: [Color(0xff3b82f6), Color(0xff60a5fa)],
          count: '0 道错题',
          fromChip: false,
        ),
        builder: (_) => const Scaffold(body: Text('错题页')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final clone = find.byKey(const ValueKey('tool-expand-clone'));
    expect(clone, findsOneWidget);
    // 目标页第一帧起就在放大窗口里，不是后半程才出现
    expect(find.byKey(const ValueKey('tool-expand-clip')), findsOneWidget);
    expect(find.text('错题页'), findsOneWidget);
    final mid = tester.getRect(clone);
    // 已离开卡位在放大，但还没铺满全屏
    expect(mid.width, greaterThan(source.width));
    expect(mid.width, lessThan(390));
    expect(mid.left, lessThan(source.left));
    await tester.pumpAndSettle();
    expect(clone, findsNothing);
    expect(find.text('错题页'), findsOneWidget);
    // 返回反向缩回
    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    // 窗口先缩，克隆卡面后段才淡回（与进入对称）
    expect(find.byKey(const ValueKey('tool-expand-clip')), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    expect(clone, findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('工具首页'), findsOneWidget);
  });

  testWidgets('顶部 chip 放大：280ms 小胶囊放大成整页', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('错题页')),
      ),
    );
    nav.currentState!.pushReplacement(
      CardExpandPageRoute(
        data: const ToolExpandTransition(
          source: Rect.fromLTWH(120, 52, 92, 34),
          id: 'notes',
          name: '笔记本',
          desc: '',
          icon: LineIconName.edit,
          gradient: [Color(0xff22c55e), Color(0xff4ade80)],
          count: '',
          fromChip: true,
        ),
        builder: (_) => const Scaffold(body: Text('笔记页')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final clone = find.byKey(const ValueKey('tool-expand-clone'));
    expect(clone, findsOneWidget);
    expect(tester.getRect(clone).width, greaterThan(92));
    await tester.pumpAndSettle();
    expect(find.text('笔记页'), findsOneWidget);
  });

  testWidgets('chip 互切旧页不反向缩回', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => ToolExpandTransition.suppressReverseShrink = false);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('工具首页')),
      ),
    );
    nav.currentState!.push(
      CardExpandPageRoute(
        data: const ToolExpandTransition(
          source: Rect.fromLTWH(20, 120, 266, 300),
          id: 'mistakes',
          name: '错题本',
          desc: '',
          icon: LineIconName.notebook,
          gradient: [Color(0xff3b82f6), Color(0xff60a5fa)],
          count: '',
          fromChip: false,
        ),
        builder: (_) => const Scaffold(body: Text('错题页')),
      ),
    );
    await tester.pumpAndSettle();
    ToolExpandTransition.suppressReverseShrink = true;
    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    // 静止垫底：无克隆卡缩回、无裁剪窗口
    expect(find.byKey(const ValueKey('tool-expand-clone')), findsNothing);
    expect(find.byKey(const ValueKey('tool-expand-clip')), findsNothing);
    expect(find.text('错题页'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('工具首页'), findsOneWidget);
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
