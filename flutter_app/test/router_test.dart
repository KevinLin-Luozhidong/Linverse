import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/routing/app_router.dart';
import 'package:linverse_app/shell/app_shell.dart';
import 'package:linverse_app/tools/tools_home.dart'
    show
        LineIconName,
        MiniChip,
        ToolChipRegistry,
        ToolFlyOverlay,
        ToolFlyTransition,
        ToolPanelIn,
        ToolsWorkspaceBar;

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

  testWidgets('点卡原站时序：工作区立刻出现、克隆卡缩小飞进 chip', (tester) async {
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
      InstantPageRoute(
        builder: (_) => const Scaffold(
          body: ToolFlyOverlay(
            data: ToolFlyTransition(
              source: source,
              id: 'mistakes',
              name: '错题本',
              desc: '拍照收录错题',
              icon: LineIconName.notebook,
              gradient: [Color(0xff3b82f6), Color(0xff60a5fa)],
              count: '3 道错题',
            ),
            child: Column(
              children: [
                ToolsWorkspaceBar(active: 'mistakes'),
                Expanded(child: ToolPanelIn(child: Text('错题页'))),
              ],
            ),
          ),
        ),
      ),
    );
    // 同一帧工作区已出现（原站 display 显隐，无路由转场）
    await tester.pump();
    expect(find.text('错题页'), findsOneWidget);
    expect(find.byType(MiniChip), findsWidgets);
    // 克隆卡先停原位
    final fly = find.byKey(const ValueKey('tool-fly-card'));
    expect(fly, findsOneWidget);
    expect(tester.getRect(fly), source);
    // 150ms 缩小飞向 chip：中途已变小、向左上移动
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.getRect(fly), source);
    await tester.pump(const Duration(milliseconds: 75));
    final mid = tester.getRect(fly);
    final target = ToolChipRegistry.rectOf('mistakes')!;
    final progress = const Cubic(.32, .72, 0, 1).transform(.5);
    final expected = Rect.lerp(source, target, progress)!;
    expect(mid.left, closeTo(expected.left, .01));
    expect(mid.top, closeTo(expected.top, .01));
    expect(mid.width, closeTo(expected.width, .01));
    expect(mid.height, closeTo(expected.height, .01));
    // 飞到 chip 位置后移除（220ms 兜底内）
    await tester.pump(const Duration(milliseconds: 74));
    expect(fly, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(fly, findsNothing);
    expect(ToolChipRegistry.rectOf('mistakes'), isNotNull);
    // 返回瞬间回首页（原站无反向动画）
    nav.currentState!.pop();
    await tester.pump();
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
    expect((opacity.child! as Transform).transform.getTranslation().x, 28);
    await tester.pump(const Duration(milliseconds: 140));
    opacity = tester.widget<Opacity>(
      find.ancestor(of: find.text('面板'), matching: find.byType(Opacity)),
    );
    final progress = const Cubic(.32, .72, 0, 1).transform(.5);
    expect(opacity.opacity, closeTo(progress, .001));
    final transform = tester.widget<Transform>(
      find.ancestor(of: find.text('面板'), matching: find.byType(Transform)),
    );
    final dx = transform.transform.getTranslation().x;
    expect(dx, closeTo(28 * (1 - progress), .001));
    await tester.pump(const Duration(milliseconds: 140));
    opacity = tester.widget<Opacity>(
      find.ancestor(of: find.text('面板'), matching: find.byType(Opacity)),
    );
    expect(opacity.opacity, 1);
  });

  testWidgets('tabIn 每次切回 250ms 竖移 8px，底栏不动', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AppShell(tab: AppTab.assistant, recentTitles: []),
      ),
    );
    await tester.pumpAndSettle();
    final tools = find.byKey(const ValueKey('shell-tools'));
    final tab = find.byKey(const ValueKey('tabbar-tab-tools'));
    final position = tester.getRect(tab);
    void check(double progress) {
      final opacity = tester.widget<Opacity>(
        find.ancestor(of: tools, matching: find.byType(Opacity)).first,
      );
      expect(opacity.opacity, closeTo(progress, .001));
      final offset = (opacity.child! as Transform).transform.getTranslation();
      expect(offset.y, closeTo(8 * (1 - progress), .001));
      expect(tester.getRect(tab), position);
    }

    for (var round = 0; round < 2; round++) {
      await tester.tap(tab);
      await tester.pump();
      expect(find.text('随时问问题'), findsNothing);
      check(0);
      await tester.pump(const Duration(milliseconds: 125));
      check(const Cubic(.32, .72, 0, 1).transform(.5));
      await tester.pump(const Duration(milliseconds: 125));
      check(1);
      await tester.tap(find.byKey(const ValueKey('tabbar-tab-assistant')));
      await tester.pump();
      expect(tools, findsNothing);
      await tester.pump(const Duration(milliseconds: 250));
    }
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
