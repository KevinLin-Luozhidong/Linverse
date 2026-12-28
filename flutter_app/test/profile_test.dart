import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/auth/repository.dart' as auth;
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

class FakeProfileRepository implements ProfileRepository {
  FakeProfileRepository({
    this.failOnCall,
    this.favorites = const [],
    this.session,
  });

  final ProfileAuth? session;
  final int? failOnCall;
  final List<AssistantFavorite> favorites;
  int calls = 0;

  @override
  Future<Profile> load() async {
    calls++;
    if (calls == failOnCall) throw StateError('internal');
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
}

extension on WidgetTester {
  Future<void> openProfile(
    FakeProfileRepository repository, {
    double width = 320,
  }) async {
    await binding.setSurfaceSize(Size(width, 700));
    addTearDown(() => binding.setSurfaceSize(null));
    await pumpWidget(
      LinverseApp(
        profileRepository: repository,
        repository:
            repository.session ?? const auth.UnavailableAuthRepository(),
      ),
    );
    await selectLabel('个人中心');
  }

  Future<void> selectLabel(String label) async {
    final target = find.text(label).last;
    await ensureVisible(target);
    await pumpAndSettle();
    await tap(target);
    await pumpAndSettle();
  }
}

void main() {
  testWidgets('窄屏单栏显示资料、每周报告与收藏空态', (tester) async {
    await tester.openProfile(FakeProfileRepository());
    for (final text in [
      '小林',
      '@lin\nlin@example.com',
      '本周题量 20 题',
      '正确率 85%',
      '薄弱点：函数、数列',
      '每日题量趋势：4 → 6 → 10',
      '暂无收藏会话',
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    expect(
      tester.getTopLeft(find.text('学习报告')).dy,
      greaterThan(tester.getBottomLeft(find.text('账号设置')).dy),
    );
  });

  const favorites = [
    AssistantFavorite(
      'fav',
      '函数复习',
      conversationId: 'chat',
      message: AssistantMessage(
        id: 'msg',
        question: '如何求导？',
        answer: '',
        modelName: 'test',
      ),
    ),
  ];

  testWidgets('退出后返回及切换标签均不展示旧资料、报告和收藏', (tester) async {
    final repository = FakeProfileRepository(
      session: ProfileAuth(),
      favorites: favorites,
    );
    await tester.openProfile(repository);
    expect(find.text('函数复习'), findsOneWidget);
    await tester.selectLabel('账号设置');
    await tester.selectLabel('退出登录');
    await tester.selectLabel('确认退出');
    await tester.pageBack();
    await tester.pumpAndSettle();
    void expectSignedOut() {
      expect(find.text('请登录后查看个人资料'), findsOneWidget);
      for (final text in [
        '小林',
        '@lin\nlin@example.com',
        '本周题量 20 题',
        '函数复习',
        '如何求导？',
      ]) {
        expect(find.text(text), findsNothing);
      }
      expect(repository.calls, 1);
    }

    expectSignedOut();
    await tester.selectLabel('学习工具');
    await tester.selectLabel('个人中心');
    expectSignedOut();
  });

  testWidgets('修改用户名和换绑邮箱后返回分别刷新资料', (tester) async {
    final repository = FakeProfileRepository(session: ProfileAuth());
    await tester.openProfile(repository, width: 390);
    Future<void> edit(String label, List<String> values) async {
      await tester.selectLabel('账号设置');
      await tester.selectLabel(label);
      for (final (index, value) in values.indexed) {
        final field = find.byType(TextFormField).at(index);
        await tester.ensureVisible(field);
        await tester.enterText(field, value);
        await tester.pumpAndSettle();
      }
      await tester.selectLabel('保存修改');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }

    await edit('修改用户名', ['student2', 'studyMore']);
    expect(find.text('@student2\nlin@example.com'), findsOneWidget);
    expect(repository.calls, 2);
    await edit('换绑邮箱', ['studyMore', '123456', 'new@example.org', '654321']);
    expect(find.text('@student2\nnew@example.org'), findsOneWidget);
    expect(repository.calls, 3);
  });

  testWidgets('桌面两栏展示会话收藏', (tester) async {
    await tester.openProfile(
      FakeProfileRepository(favorites: favorites),
      width: 1024,
    );
    expect(find.text('函数复习'), findsOneWidget);
    expect(find.text('如何求导？'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('学习报告')).dx,
      greaterThan(tester.getTopRight(find.text('小林')).dx),
    );
  });

  testWidgets('深浅色、字号与通知切换不重新请求，跨标签保留', (tester) async {
    final repository = FakeProfileRepository();
    await tester.openProfile(repository);
    BuildContext context() => tester.element(find.text('学习报告'));
    await tester.selectLabel('深色模式');
    expect(Theme.of(context()).brightness, Brightness.dark);
    await tester.selectLabel('标准');
    await tester.selectLabel('特大');
    expect(MediaQuery.textScalerOf(context()).scale(10), closeTo(13, 0.01));
    await tester.selectLabel('学习通知');
    expect(repository.calls, 1);
    await tester.selectLabel('学习工具');
    await tester.selectLabel('个人中心');
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile).last).value,
      isTrue,
    );
    await tester.selectLabel('深色模式');
    expect(Theme.of(context()).brightness, Brightness.light);
  });

  testWidgets('账号设置直接返回后刷新失败不保留旧数据，重试恢复', (tester) async {
    final repository = FakeProfileRepository(
      failOnCall: 2,
      favorites: favorites,
    );
    await tester.openProfile(repository);
    await tester.selectLabel('账号设置');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(repository.calls, 2);
    expect(find.text('个人资料加载失败'), findsOneWidget);
    expect(find.text('小林'), findsNothing);
    expect(find.text('本周题量 20 题'), findsNothing);
    expect(find.text('函数复习'), findsNothing);
    await tester.selectLabel('重试');
    expect(find.text('函数复习'), findsOneWidget);
  });

  testWidgets('加载失败不伪装空收藏，重试恢复', (tester) async {
    final repository = FakeProfileRepository(failOnCall: 1);
    await tester.openProfile(repository);
    expect(find.text('个人资料加载失败'), findsOneWidget);
    expect(find.text('暂无收藏会话'), findsNothing);
    await tester.selectLabel('重试');
    expect(repository.calls, 2);
    expect(find.text('小林'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });
}
