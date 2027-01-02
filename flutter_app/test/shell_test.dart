import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/api_client.dart';
import 'package:linverse_app/assistant/assistant_page.dart';
import 'package:linverse_app/assistant/library_pane.dart';
import 'package:linverse_app/profile/profile_page.dart';
import 'package:linverse_app/profile/repository.dart';
import 'package:linverse_app/shell/app_shell.dart';
import 'package:linverse_app/theme/glass.dart';
import 'package:linverse_app/theme/press_scale.dart';

/// 桌面边栏 / 全局外壳定向测试：对照原站 App.tsx + styles.css
/// 边栏品牌区、tab 填充图标、个人中心子项、底部打卡、
/// 切 tab 状态保留、重复点个人中心回主页、底栏按下 scale。
class FakeProfileRepository
    implements ProfileRepository, ProfileStatsRepository {
  FakeProfileRepository({this.streak = 5, this.checked = false});

  int streak;
  bool checked;
  Object? checkinError;
  int checkinCalls = 0;

  static String todayKey() {
    final d = DateTime.now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  @override
  Future<Profile> load() async => const Profile(
    nickname: '我',
    username: '1',
    email: '',
    report: LearningReport(
      weeklyQuestions: 0,
      accuracyPercent: null,
      weakTopics: [],
    ),
    favorites: [],
  );

  @override
  Future<ProfileStats> loadStats() async => ProfileStats(
    streakDays: streak,
    mistakeCount: 0,
    recentCheckins: checked ? [todayKey()] : const [],
  );

  @override
  Future<List<ProfileBadge>> loadBadges() async => const [];

  @override
  Future<ProfileAccountState> loadAccountState() async =>
      const ProfileAccountState(id: '1');

  @override
  Future<void> checkin() async {
    checkinCalls++;
    if (checkinError case final error?) throw error;
    checked = true;
    streak++;
  }
}

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 60));
    await pump(const Duration(milliseconds: 350));
  }

  Future<void> pumpShell(
    Size size, {
    AppTab tab = AppTab.assistant,
    ProfileRepository? profileRepository,
  }) async {
    await binding.setSurfaceSize(size);
    addTearDown(() => binding.setSurfaceSize(null));
    await pumpWidget(
      MaterialApp(
        home: AppShell(
          tab: tab,
          recentTitles: const [],
          profileRepository:
              profileRepository ?? const UnavailableProfileRepository(),
        ),
      ),
    );
    await settle();
  }
}

Finder key(String value) => find.byKey(ValueKey(value));

void main() {
  testWidgets('桌面边栏：品牌区 + tab + 打卡按钮（未打卡）', (tester) async {
    final fake = FakeProfileRepository(streak: 5);
    await tester.pumpShell(const Size(1280, 800), profileRepository: fake);
    expect(key('app-sidebar'), findsOneWidget);
    expect(key('app-tabbar'), findsNothing);
    expect(find.text('L'), findsOneWidget);
    expect(find.text('Linverse'), findsOneWidget);
    expect(find.text('AI 学习助手 · 33 本课本在库'), findsOneWidget);
    expect(find.text('AI助手'), findsOneWidget);
    expect(find.text('学习工具'), findsOneWidget);
    expect(find.text('个人中心'), findsOneWidget);
    // 个人中心子项只在个人中心 tab 出现
    expect(key('sidebar-sub-settings'), findsNothing);
    expect(find.text('连续打卡 5 天'), findsOneWidget);
    expect(find.text('今日未打卡，点一下打卡'), findsOneWidget);
  });

  testWidgets('桌面打卡：未打卡点击直接打卡（乐观 + toast）', (tester) async {
    final fake = FakeProfileRepository(streak: 5);
    await tester.pumpShell(const Size(1280, 800), profileRepository: fake);
    await tester.tap(key('sidebar-checkin'));
    await tester.settle();
    expect(fake.checkinCalls, 1);
    expect(find.text('连续打卡 6 天'), findsOneWidget);
    expect(find.text('✓ 今日已打卡'), findsOneWidget);
    expect(find.text('打卡成功'), findsOneWidget);
    // 仍在助手页，不跳转
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('桌面打卡：已打卡点击进个人中心', (tester) async {
    final fake = FakeProfileRepository(streak: 5, checked: true);
    await tester.pumpShell(const Size(1280, 800), profileRepository: fake);
    expect(find.text('✓ 今日已打卡'), findsOneWidget);
    await tester.tap(key('sidebar-checkin'));
    await tester.settle();
    expect(fake.checkinCalls, 0);
    // 个人中心子项出现 = 已进个人中心
    expect(key('sidebar-sub-profile'), findsOneWidget);
    expect(key('sidebar-sub-settings'), findsOneWidget);
    expect(key('sidebar-sub-report'), findsOneWidget);
  });

  testWidgets('桌面打卡：失败回滚 + toast', (tester) async {
    final fake = FakeProfileRepository(streak: 5)
      ..checkinError = StateError('internal');
    await tester.pumpShell(const Size(1280, 800), profileRepository: fake);
    await tester.tap(key('sidebar-checkin'));
    await tester.settle();
    expect(find.text('连续打卡 5 天'), findsOneWidget);
    expect(find.text('今日未打卡，点一下打卡'), findsOneWidget);
    expect(find.text('打卡失败'), findsOneWidget);
    expect(find.textContaining('internal'), findsNothing);
    fake.checkinError = const ApiError('timeout', message: '请求超时');
    await tester.tap(key('sidebar-checkin'));
    await tester.settle();
    expect(find.text('请求超时'), findsOneWidget);
    expect(fake.checkinCalls, 2);
  });

  testWidgets('桌面打卡：无统计仓库禁用 opacity .6', (tester) async {
    await tester.pumpShell(const Size(1280, 800));
    expect(find.text('每日打卡'), findsOneWidget);
    final opacity = tester.widget<Opacity>(
      find.ancestor(of: key('sidebar-checkin'), matching: find.byType(Opacity)),
    );
    expect(opacity.opacity, .6);
    await tester.tap(key('sidebar-checkin'));
    await tester.settle();
    expect(find.text('随时问问题'), findsWidgets);
    expect(find.text('打卡成功'), findsNothing);
  });

  testWidgets('桌面个人中心子项：设置/学习报告/个人中心切换', (tester) async {
    final fake = FakeProfileRepository();
    await tester.pumpShell(
      const Size(1280, 800),
      tab: AppTab.me,
      profileRepository: fake,
    );
    await tester.tap(key('sidebar-sub-settings'));
    await tester.settle();
    expect(find.text('AI 接口'), findsWidgets);
    await tester.tap(key('sidebar-sub-report'));
    await tester.settle();
    expect(find.text('连续打卡天'), findsOneWidget);
    await tester.tap(key('sidebar-sub-profile'));
    await tester.settle();
    expect(find.text('连续打卡天'), findsNothing);
    expect(find.text('学习打卡'), findsWidgets);
  });

  testWidgets('桌面重复点个人中心回主页', (tester) async {
    final fake = FakeProfileRepository();
    await tester.pumpShell(
      const Size(1280, 800),
      tab: AppTab.me,
      profileRepository: fake,
    );
    await tester.tap(key('sidebar-sub-settings'));
    await tester.settle();
    expect(find.text('AI 接口'), findsWidgets);
    await tester.tap(key('sidebar-tab-me'));
    await tester.settle();
    expect(find.text('AI 接口'), findsNothing);
    expect(find.text('学习打卡'), findsWidgets);
  });

  testWidgets('断点：1023 底栏、1024 边栏', (tester) async {
    await tester.pumpShell(const Size(1023, 720));
    expect(key('app-tabbar'), findsOneWidget);
    expect(key('app-sidebar'), findsNothing);
    await tester.pumpShell(const Size(1024, 720));
    expect(key('app-sidebar'), findsOneWidget);
    expect(key('app-tabbar'), findsNothing);
    expect(find.text('Linverse'), findsOneWidget);
  });

  testWidgets('切 tab 状态保留：助手草稿不丢', (tester) async {
    await tester.pumpShell(const Size(390, 844));
    final input = find.byType(TextField).first;
    await tester.enterText(input, '草稿123');
    await tester.settle();
    await tester.tap(key('tabbar-tab-tools'));
    await tester.settle();
    expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
    await tester.tap(key('tabbar-tab-me'));
    await tester.settle();
    await tester.tap(key('tabbar-tab-assistant'));
    await tester.settle();
    expect(find.text('草稿123'), findsOneWidget);
  });

  testWidgets('手机重复点个人中心回主页', (tester) async {
    final fake = FakeProfileRepository();
    await tester.pumpShell(
      const Size(390, 844),
      tab: AppTab.me,
      profileRepository: fake,
    );
    // 页内进设置（更多区「设置」行）
    final settingsRow = find.text('设置').last;
    await tester.scrollUntilVisible(
      settingsRow,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.settle();
    await tester.tap(settingsRow);
    await tester.settle();
    expect(find.text('AI 接口'), findsWidgets);
    await tester.tap(key('tabbar-tab-me'));
    await tester.settle();
    expect(find.text('AI 接口'), findsNothing);
    expect(find.text('学习打卡'), findsWidgets);
  });

  testWidgets('底栏按下 scale .92', (tester) async {
    await tester.pumpShell(const Size(390, 844));
    final press = find.ancestor(
      of: key('tabbar-tab-tools'),
      matching: find.byType(PressScale),
    );
    expect(tester.widget<PressScale>(press).scale, .92);
    final gesture = await tester.startGesture(
      tester.getCenter(key('tabbar-tab-tools')),
    );
    await tester.pump(const Duration(milliseconds: 200));
    final animated = tester.widget<AnimatedScale>(
      find.descendant(of: press, matching: find.byType(AnimatedScale)),
    );
    expect(animated.scale, .92);
    await gesture.up();
    await tester.settle();
  });

  // 桌面切页撕裂回归：边栏单份常驻页外，切 tab 不换元素
  // （旧版三页各一份、离屏动画切回重放）；助手页不再叠第二层背景。
  testWidgets('桌面切助手页：边栏单份不换人、1024 会话栏共存、草稿保留', (tester) async {
    await tester.pumpShell(const Size(1024, 720));
    // 视口 1024：边栏 240 + 会话栏 288 并列（断点按视口不按剩余宽）
    expect(key('app-sidebar'), findsOneWidget);
    expect(find.byType(LibraryPane), findsOneWidget);
    expect(find.byType(Drawer), findsNothing);
    final sidebarElement = tester.element(key('app-sidebar'));
    await tester.enterText(find.byType(TextField).first, '草稿桌面');
    await tester.settle();
    await tester.tap(key('sidebar-tab-tools'));
    await tester.settle();
    await tester.tap(key('sidebar-tab-me'));
    await tester.settle();
    await tester.tap(key('sidebar-tab-assistant'));
    await tester.settle();
    // 全树（含离屏页）只有一份边栏，且是同一个元素
    expect(
      find.byKey(const ValueKey('app-sidebar'), skipOffstage: false),
      findsOneWidget,
    );
    expect(tester.element(key('app-sidebar')), same(sidebarElement));
    expect(find.text('草稿桌面'), findsOneWidget);
    // 背景光晕全屏只有 shell 一层，助手页内不再重复叠
    expect(find.byType(GlassBackground), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AssistantPage),
        matching: find.byType(GlassBackground),
      ),
      findsNothing,
    );
  });

  testWidgets('查漏覆盖层高亮学习工具（桌面边栏 + 手机底栏）', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        home: TabOverlay(tab: AppTab.tools, child: Text('查漏内容')),
      ),
    );
    await tester.settle();
    expect(key('app-sidebar'), findsOneWidget);
    expect(find.text('查漏内容'), findsOneWidget);
    final semantics = tester.getSemantics(key('sidebar-tab-tools'));
    expect(semantics.flagsCollection.isSelected, Tristate.isTrue);

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpWidget(
      const MaterialApp(
        home: TabOverlay(tab: AppTab.tools, child: Text('查漏内容')),
      ),
    );
    await tester.settle();
    expect(key('app-tabbar'), findsOneWidget);
    final phoneSemantics = tester.getSemantics(key('tabbar-tab-tools'));
    expect(phoneSemantics.flagsCollection.isSelected, Tristate.isTrue);
  });

  testWidgets('覆盖层子页不继承黄下划线错误文本样式', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: TabOverlay(tab: AppTab.me, child: Text('设置')),
      ),
    );
    await tester.settle();
    final context = tester.element(find.text('设置'));
    expect(
      DefaultTextStyle.of(context).style.decoration,
      isNot(TextDecoration.underline),
    );
  });
}
