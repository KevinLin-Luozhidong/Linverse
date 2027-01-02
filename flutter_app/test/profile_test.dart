import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/api_client.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/auth/repository.dart' as auth;
import 'package:linverse_app/platform/local_storage.dart';
import 'package:linverse_app/profile/profile_page.dart'
    show
        ProfileAccountState,
        ProfileBadge,
        ProfilePage,
        ProfileStats,
        ProfileStatsRepository;
import 'package:linverse_app/profile/repository.dart';

class ProfileAuth extends auth.UnavailableAuthRepository {
  auth.Account? account = (
    username: 'lin',
    email: 'lin@example.com',
    nickname: '小林',
  );

  @override
  Future<auth.Account?> currentAccount() async => account;

  @override
  Future<auth.AuthResult> logout({required bool allDevices}) async {
    account = null;
    return (message: '已退出', requiresLogin: true);
  }

  @override
  Future<auth.AuthResult> changeUsername(auth.ChangeUsername request) async {
    account = (
      username: request.username,
      email: account!.email,
      nickname: '小林',
    );
    return (message: '已修改', requiresLogin: false);
  }

  @override
  Future<auth.AuthResult> changeEmail(auth.ChangeEmail request) async {
    account = (
      username: account!.username,
      email: request.email,
      nickname: '小林',
    );
    return (message: '已换绑', requiresLogin: false);
  }
}

class FakeProfileRepository
    implements ProfileRepository, ProfileStatsRepository, SettingsRepository {
  FakeProfileRepository({
    this.failOnCall,
    this.profileFailOnCall,
    this.favorites = const [],
    this.session,
  });

  final ProfileAuth? session;

  /// 第几次 loadStats 失败（原站统计加载失败态）。
  final int? failOnCall;
  final int? profileFailOnCall;
  final List<AssistantFavorite> favorites;
  int calls = 0;
  int statsCalls = 0;
  int checkins = 0;
  final profileErrors = <Object>[];
  final statsErrors = <Object>[];

  /// 打卡接口挂起开关：乐观更新测试用（接口没回来按钮就该变已打卡）。
  Completer<void>? checkinGate;

  /// 打卡接口失败开关：回滚测试用。
  bool failCheckin = false;

  static String _day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Future<Profile> load() async {
    calls++;
    if (profileErrors.isNotEmpty) throw profileErrors.removeAt(0);
    if (calls == profileFailOnCall) throw StateError('网络连接失败');
    return Profile(
      nickname: '小林',
      username: session?.account?.username ?? 'lin',
      email: session?.account?.email ?? 'lin@example.com',
      report: const LearningReport(
        weeklyQuestions: 20,
        accuracyPercent: 85,
        weakTopics: ['函数', '数列'],
        dailyQuestions: [4, 6, 10],
      ),
      favorites: favorites,
    );
  }

  @override
  Future<ProfileStats> loadStats() async {
    statsCalls++;
    if (statsErrors.isNotEmpty) throw statsErrors.removeAt(0);
    if (statsCalls == failOnCall) throw StateError('internal');
    final now = DateTime.now();
    return ProfileStats(
      streakDays: checkins > 0 ? 4 : 3,
      mistakeCount: 20,
      masteredMistakeCount: 12,
      noteCount: 6,
      wordCount: 25,
      checkinDays: 9 + checkins,
      recentCheckins: [
        _day(now.subtract(const Duration(days: 1))),
        if (checkins > 0) _day(now),
      ],
    );
  }

  @override
  Future<List<ProfileBadge>> loadBadges() async => const [
    ProfileBadge('first-mistake', true),
    ProfileBadge('streak-7', false),
  ];

  @override
  Future<ProfileAccountState> loadAccountState() async =>
      const ProfileAccountState(id: '1001');

  @override
  Future<void> checkin() async {
    checkins++;
    if (checkinGate != null) await checkinGate!.future;
    if (failCheckin) throw StateError('internal');
  }

  // ---- SettingsRepository：内存后端，设置保存/外观字体持久化走真路径 ----
  BackendSettings backendSettings = const BackendSettings(
    aiProvider: 'custom',
    aiEndpoint: 'https://open.bigmodel.cn/api/paas/v4/chat/completions',
    aiModel: 'glm-4v-flash',
  );

  @override
  Future<String?> currentProfileId() async => '1001';

  @override
  Future<List<AccountProfile>> fetchProfiles() async => const [
    AccountProfile(id: '1001', name: '小林'),
  ];

  @override
  Future<AccountProfile> renameProfile(String id, String name) async =>
      AccountProfile(id: id, name: name);

  @override
  Future<void> clearSession() async {}

  @override
  Future<BackendSettings> loadSettings(String profileId) async =>
      backendSettings;

  @override
  Future<void> saveSettings(
    String profileId,
    Map<String, Object?> patch,
  ) async {
    backendSettings = BackendSettings(
      fontSize: patch['fontSize'] as String? ?? backendSettings.fontSize,
      theme: patch['theme'] as String? ?? backendSettings.theme,
      aiProvider: patch['aiProvider'] as String? ?? backendSettings.aiProvider,
      aiModel: patch['aiModel'] as String? ?? backendSettings.aiModel,
      aiEndpoint: patch['aiEndpoint'] as String? ?? backendSettings.aiEndpoint,
    );
  }

  @override
  Future<List<String>> listModels({
    required String provider,
    required String profileId,
    required String aiKey,
  }) async => const [];

  @override
  Future<bool> dangerPasswordSet() async => true;

  @override
  Future<void> setDangerPassword(
    String password, {
    String? oldPassword,
  }) async {}

  @override
  Future<String> verifyOwner(String password) async => 'owner-token';

  @override
  Future<bool> signupAllowed() async => true;

  @override
  Future<bool> setSignupAllowed(bool allow, String dangerPassword) async =>
      allow;

  @override
  Future<void> wipeAll(String dangerPassword) async {}

  @override
  Future<String> uploadImage(
    List<int> bytes, {
    required String filename,
    required String mimeType,
  }) async => 'https://example.com/avatar.png';

  @override
  Future<AccountProfile> setAvatar(String id, String avatarUrl) async =>
      AccountProfile(id: id, name: '小林', avatarUrl: avatarUrl);
}

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 100));
    await pump(const Duration(milliseconds: 450));
  }

  Future<void> openProfile(
    FakeProfileRepository repository, {
    double width = 320,
    String? initialRoute,
  }) async {
    await binding.setSurfaceSize(Size(width, 900));
    addTearDown(() => binding.setSurfaceSize(null));
    await pumpWidget(
      LinverseApp(
        key: UniqueKey(),
        initialRoute: initialRoute,
        profileRepository: repository,
        repository:
            repository.session ?? const auth.UnavailableAuthRepository(),
      ),
    );
    await settle();
    if (initialRoute == null) await selectLabel('个人中心');
  }

  Future<void> selectLabel(String label) async {
    final target = find.text(label).last;
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }

  Future<void> tapBack() async {
    final target = find.bySemanticsLabel('返回');
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }

  Future<void> openAccount() async {
    // 原站设置无「账号设置」行（已删自创行）；账号页走 /account 路由直达
    await selectLabel('设置');
    await selectLabel('个人资料');
    final navigator = state<NavigatorState>(find.byType(Navigator).first);
    navigator.pushNamed('/account');
    await settle();
  }
}

void main() {
  const favorites = [
    AssistantFavorite(
      'fav',
      '函数复习',
      conversationId: 'chat',
      message: AssistantMessage(
        id: 'msg',
        question: '如何求导？',
        answer: '用求导公式',
        modelName: 'test',
      ),
    ),
  ];

  testWidgets('窄屏主页统计打卡徽章，打卡后报告更新', (tester) async {
    final repository = FakeProfileRepository();
    await tester.openProfile(repository);
    for (final text in [
      '个人中心',
      '小林',
      '连续打卡',
      '累计刷题',
      '最近 7 天',
      '学习打卡',
      '已掌握 12/20',
      '成长记录',
      '成就徽章',
      '2/6',
      '初露锋芒',
      '七日连击',
      '更多',
      '设置',
      '学习报告',
    ]) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    expect(
      tester.getTopLeft(find.text('设置').last).dy,
      lessThan(tester.getTopLeft(find.text('学习报告').last).dy),
    );
    await tester.selectLabel('每日打卡');
    expect(repository.checkins, 1);
    expect(find.text('打卡成功'), findsOneWidget);
    expect(find.text('✓ 今日已打卡'), findsOneWidget);
    await tester.selectLabel('学习报告');
    for (final text in [
      '连续打卡天',
      '刷题量',
      '笔记数',
      '生词数',
      '累计打卡',
      '10 天',
      '徽章进度',
      '1 / 2',
      '学习建议',
      '攒了 20 道错题，花 10 分钟过一遍，比刷 50 道新题管用',
    ]) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    await tester.tapBack();
    expect(find.text('学习打卡'), findsOneWidget);
  });

  testWidgets('打卡乐观更新：接口没回来按钮先变已打卡，成功后提示', (tester) async {
    final repository = FakeProfileRepository()..checkinGate = Completer<void>();
    await tester.openProfile(repository);
    final target = find.text('每日打卡').last;
    await tester.ensureVisible(target);
    await tester.settle();
    await tester.tap(target);
    await tester.pump();
    // 接口还挂着：按钮已是已打卡（不卡在「打卡中…」），成功提示还没出
    expect(find.text('✓ 今日已打卡'), findsOneWidget);
    expect(find.text('打卡中…'), findsNothing);
    expect(find.text('打卡成功'), findsNothing);
    repository.checkinGate!.complete();
    await tester.settle();
    expect(repository.checkins, 1);
    expect(find.text('打卡成功'), findsOneWidget);
    expect(find.text('✓ 今日已打卡'), findsOneWidget);
  });

  testWidgets('打卡失败回滚：按钮回到每日打卡并提示打卡失败', (tester) async {
    final repository = FakeProfileRepository()..failCheckin = true;
    await tester.openProfile(repository);
    await tester.selectLabel('每日打卡');
    expect(repository.checkins, 1);
    expect(find.text('打卡失败'), findsOneWidget);
    expect(find.text('✓ 今日已打卡'), findsNothing);
    expect(find.text('每日打卡'), findsWidgets);
  });

  testWidgets('退出后返回及切换标签均不展示旧资料和统计', (tester) async {
    final repository = FakeProfileRepository(
      session: ProfileAuth(),
      favorites: favorites,
    );
    await tester.openProfile(repository);
    expect(find.text('小林'), findsWidgets);
    await tester.openAccount();
    await tester.selectLabel('退出登录');
    await tester.selectLabel('确认退出');
    expect(find.text('已退出'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.settle();
    // 回到设置子页，再退回主页；常驻不重挂载，active 刷新后按未登录呈现
    await tester.tapBack();
    await tester.tapBack();
    await tester.selectLabel('学习工具');
    await tester.selectLabel('个人中心');
    void expectSignedOut() {
      expect(find.text('我'), findsWidgets);
      for (final text in ['小林', '连续打卡', '累计刷题', '函数复习', '如何求导？']) {
        expect(find.text(text), findsNothing, reason: text);
      }
      expect(repository.calls, 1);
    }

    expectSignedOut();
  });

  testWidgets('修改用户名和换绑邮箱后返回分别刷新资料', (tester) async {
    final repository = FakeProfileRepository(session: ProfileAuth());
    await tester.openProfile(repository, width: 390);
    Future<void> edit(String label, List<String> values) async {
      // 设置无「账号设置」行（原站同款），账号页走 /account 路由直达
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .pushNamed('/account');
      await tester.settle();
      await tester.selectLabel(label);
      for (final (index, value) in values.indexed) {
        final field = find.byType(TextFormField).at(index);
        await tester.ensureVisible(field);
        await tester.enterText(field, value);
        await tester.settle();
      }
      await tester.selectLabel('保存修改');
      await tester.binding.handlePopRoute();
      await tester.settle();
      // 退回主页 + 切标签回来各原地刷新一次资料，再回到个人资料子页
      await tester.tapBack();
      await tester.tapBack();
      await tester.selectLabel('学习工具');
      await tester.selectLabel('个人中心');
      await tester.selectLabel('设置');
      await tester.selectLabel('个人资料');
    }

    await tester.selectLabel('设置');
    await tester.selectLabel('个人资料');
    await edit('修改用户名', ['student2', 'studyMore']);
    // 初始 1 次 + 退回主页刷新 1 次 + 切标签回来刷新 1 次（不重挂载）
    expect(repository.calls, 3);
    expect(repository.session!.account!.username, 'student2');
    await edit('换绑邮箱', ['studyMore', '123456', 'new@example.org', '654321']);
    expect(repository.calls, 5);
    expect(repository.session!.account!.email, 'new@example.org');
  });

  testWidgets('桌面统计打卡横排、徽章一排，独立收藏页不可达', (tester) async {
    final repository = FakeProfileRepository(favorites: favorites);
    await tester.openProfile(repository, width: 1280);
    expect(
      tester.getTopLeft(find.text('已掌握 12/20')).dx,
      greaterThan(tester.getTopLeft(find.text('连续打卡')).dx),
    );
    expect(find.text('登峰造极'), findsOneWidget);
    // 独立收藏页是原站死代码；直达 view=favorites 落个人中心主页，
    // 收藏只在助手抽屉里。
    await tester.openProfile(
      repository,
      width: 390,
      initialRoute: '/?tab=me&view=favorites',
    );
    expect(find.text('我的收藏'), findsNothing);
    expect(find.text('连续打卡'), findsOneWidget);
  });

  testWidgets('外观与字体大小切换即时生效不重新请求，跨标签保留', (tester) async {
    final repository = FakeProfileRepository();
    await tester.openProfile(repository, width: 390);
    BuildContext context() => tester.element(find.byType(Scaffold).first);
    await tester.selectLabel('设置');
    await tester.selectLabel('外观');
    await tester.selectLabel('深色');
    expect(Theme.of(context()).brightness, Brightness.dark);
    expect(find.text('已保存'), findsOneWidget);
    await tester.tapBack();
    await tester.selectLabel('字体大小');
    await tester.selectLabel('大');
    expect(MediaQuery.textScalerOf(context()).scale(10), closeTo(11.25, 0.01));
    expect(repository.calls, 1);
    expect(repository.statsCalls, 2); // 含助手页错题条一次
    await tester.tapBack();
    await tester.tapBack();
    await tester.selectLabel('学习工具');
    await tester.selectLabel('个人中心');
    await tester.selectLabel('设置');
    expect(find.text('深色'), findsWidgets);
    expect(find.text('大'), findsWidgets);
    await tester.selectLabel('外观');
    await tester.selectLabel('浅色');
    expect(Theme.of(context()).brightness, Brightness.light);
  });

  testWidgets('账号设置返回后统计刷新失败保留旧统计，切标签再刷新恢复', (tester) async {
    final repository = FakeProfileRepository(
      failOnCall: 5, // 助手/初始/退回主页等先调四次，切标签回来第 5 次失败
      favorites: favorites,
    );
    await tester.openProfile(repository, width: 390);
    expect(find.text('连续打卡'), findsOneWidget);
    await tester.openAccount();
    await tester.binding.handlePopRoute();
    await tester.settle();
    await tester.tapBack();
    await tester.tapBack();
    // 切标签回来原地刷新统计（第 5 次失败）：不重挂载、不清空，
    // 旧统计保留、只弹 toast（原站 stats 在时错误块不出现）
    await tester.selectLabel('学习工具');
    await tester.selectLabel('个人中心');
    expect(repository.statsCalls, 5);
    expect(find.text('连续打卡'), findsOneWidget);
    expect(find.text('如果是账号问题，先去恢复账号再重试'), findsNothing);
    // 再切一次标签回来刷新成功，统计照常
    await tester.selectLabel('学习工具');
    await tester.selectLabel('个人中心');
    expect(repository.statsCalls, 6);
    expect(find.text('连续打卡'), findsOneWidget);
  });

  test('基础 API 异常只输出用户可读消息', () {
    for (final code in ['timeout', 'network_error', 'invalid_response']) {
      final error = ApiError(code);
      expect(error.toString(), error.displayMessage);
      expect(error.toString(), isNot(contains('Instance of')));
    }
  });

  testWidgets('资料与统计瞬时失败分别等 800ms 再读，成功不弹提示', (tester) async {
    const timeout = ApiError('timeout', message: '请求超时');
    const network = ApiError('network_error');
    final repository = FakeProfileRepository()
      ..profileErrors.add(timeout)
      ..statsErrors.add(network);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfilePage(repository: repository, desktop: false),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 799));
    expect((repository.calls, repository.statsCalls), (1, 1));
    expect(find.text(timeout.displayMessage), findsNothing);
    expect(find.text(network.displayMessage), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    await tester.settle();
    expect((repository.calls, repository.statsCalls), (2, 2));
    expect(find.text('连续打卡'), findsOneWidget);
    expect(find.text('小林'), findsWidgets);
    expect(find.text(timeout.displayMessage), findsNothing);
    expect(find.text(network.displayMessage), findsNothing);
  });

  testWidgets('重试等待期间离开页面不再发起请求', (tester) async {
    final repository = FakeProfileRepository()
      ..profileErrors.add(const ApiError('network_error'))
      ..statsErrors.add(const ApiError('timeout'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfilePage(repository: repository, desktop: false),
        ),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    expect((repository.calls, repository.statsCalls), (1, 1));
  });

  testWidgets('统计重试仍失败只报人话，不再自动请求', (tester) async {
    const network = ApiError('network_error');
    final repository = FakeProfileRepository()
      ..statsErrors.addAll([network, network]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfilePage(repository: repository, desktop: false),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.settle();
    expect(find.text(network.displayMessage), findsOneWidget);
    expect(find.text('加载失败：${network.displayMessage}'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect((repository.calls, repository.statsCalls), (1, 2));
  });

  testWidgets('统计加载失败不伪装空态，重试恢复', (tester) async {
    final repository = FakeProfileRepository(failOnCall: 2); // 助手页先调一次
    await tester.openProfile(repository, width: 390);
    expect(find.text('加载失败：加载失败'), findsOneWidget);
    expect(find.textContaining('internal'), findsNothing);
    expect(find.text('先打卡'), findsOneWidget);
    expect(find.text('连续打卡'), findsNothing);
    await tester.selectLabel('重试');
    expect(repository.statsCalls, 3);
    expect(find.text('小林'), findsWidgets);
    expect(find.text('连续打卡'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('个人资料加载失败显示重试，第二次成功恢复内容', (tester) async {
    final repository = FakeProfileRepository(profileFailOnCall: 1);
    await tester.openProfile(repository, width: 390);
    expect(find.text('加载失败：加载失败'), findsOneWidget);
    expect(find.textContaining('Bad state'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
    await tester.selectLabel('重试');
    expect(repository.calls, 2);
    expect(find.text('小林'), findsWidgets);
    expect(find.text('连续打卡'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('settingsNonce 只重置设置子页，active 原地刷新不丢统计', (tester) async {
    final repository = FakeProfileRepository();
    final storage = InMemoryLocalStorage({'linverse.profileId': '1001'});
    Widget page({
      String view = 'settings',
      bool active = false,
      int settingsNonce = 0,
    }) => MaterialApp(
      home: Scaffold(
        body: ProfilePage(
          repository: repository,
          desktop: false,
          view: view,
          active: active,
          settingsNonce: settingsNonce,
          localStorage: storage,
        ),
      ),
    );
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(page());
    await tester.settle();
    expect(repository.statsCalls, 1);
    // 进外观子页
    await tester.selectLabel('外观');
    expect(find.text('深色'), findsWidgets);
    // 外壳再点「设置」（settingsNonce 递增）：只回初级菜单，
    // 不整页重挂载、统计不重拉
    await tester.pumpWidget(page(settingsNonce: 1));
    await tester.settle();
    expect(find.text('外观'), findsWidgets);
    expect(find.text('深色'), findsNothing);
    expect(repository.statsCalls, 1);
    // 切回主页（active 假→真）：原地刷新统计，旧统计不闪骨架
    await tester.pumpWidget(
      page(view: 'profile', active: false, settingsNonce: 1),
    );
    await tester.settle();
    expect(find.text('连续打卡'), findsOneWidget);
    expect(repository.statsCalls, 1);
    await tester.pumpWidget(
      page(view: 'profile', active: true, settingsNonce: 1),
    );
    await tester.settle();
    expect(repository.statsCalls, 2);
    expect(find.text('连续打卡'), findsOneWidget);
  });
}
