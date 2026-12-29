import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/auth/repository.dart';
import 'package:linverse_app/auth/site_gate.dart';
import 'package:linverse_app/routing/app_router.dart';

Account _account(String id) => (username: id, email: '', nickname: '我');

class FakeGateRepository implements SiteGateRepository {
  @override
  final sessionStore = InMemoryProfileSessionStore();

  SiteStatus status = (passwordSet: true, authed: false);
  Object? statusError;
  Completer<SiteStatus>? statusPending;
  Object? verifyError;
  Completer<void>? verifyPending;
  Object? loginError;
  Object? createError;
  Object? claimError;
  List<Account>? listResult;
  Object? listError;
  String createdId = '42';
  final calls = <String>[];

  @override
  Future<SiteStatus> siteStatus() async {
    calls.add('status');
    if (statusPending != null) return statusPending!.future;
    if (statusError != null) throw statusError!;
    return status;
  }

  @override
  Future<void> siteVerify(String password) async {
    calls.add('verify:$password');
    if (verifyPending != null) await verifyPending!.future;
    if (verifyError != null) throw verifyError!;
  }

  @override
  Future<Account> accountLogin(String id, String password) async {
    calls.add('login:$id:$password');
    if (loginError != null) throw loginError!;
    await sessionStore.write(id, 'tok-$id');
    return _account(id);
  }

  @override
  Future<Account> createProfileForGate(String name) async {
    calls.add('create:$name');
    if (createError != null) throw createError!;
    await sessionStore.write(createdId, 'tok-$createdId');
    return _account(createdId);
  }

  @override
  Future<Account> claimProfileForGate(String id) async {
    calls.add('claim:$id');
    if (claimError != null) throw claimError!;
    await sessionStore.write(id, 'tok-$id');
    return _account(id);
  }

  @override
  Future<List<Account>> listProfilesForGate() async {
    calls.add('list');
    if (listError != null) throw listError!;
    if (listResult != null) return listResult!;
    final session = await sessionStore.read();
    return session == null ? [] : [_account(session.profileId)];
  }
}

SiteGateController _controller(
  FakeGateRepository repo, {
  bool? cachedPasswordSet,
  Duration fallbackDelay = const Duration(milliseconds: 2500),
}) {
  final cache = InMemorySiteGateCache();
  if (cachedPasswordSet != null) {
    unawaited(cache.writePasswordSet(cachedPasswordSet));
  }
  return SiteGateController(repo, cache: cache, fallbackDelay: fallbackDelay);
}

extension on WidgetTester {
  Future<void> pumpGate(
    SiteGateController controller, {
    String route = '/',
    Size size = const Size(390, 844),
  }) async {
    await binding.setSurfaceSize(size);
    addTearDown(() => binding.setSurfaceSize(null));
    await pumpWidget(
      LinverseApp(key: UniqueKey(), initialRoute: route, siteGate: controller),
    );
    await pump();
    await pump(const Duration(milliseconds: 300));
  }

  Future<void> settleGate() async {
    await pump();
    await pump(const Duration(milliseconds: 300));
  }

  Future<void> fillGate(int index, String value) async {
    await enterText(find.byType(TextField).at(index), value);
    await pump();
  }

  Future<void> tapGate(String label) async {
    await tap(find.text(label).last);
    await settleGate();
  }

  List<String?> hints() => [
    for (final field in widgetList<TextField>(find.byType(TextField)))
      field.decoration?.hintText,
  ];
}

void main() {
  testWidgets('gate loading 后进访问密码门，autofocus 与 Enter 提交', (tester) async {
    final repo = FakeGateRepository()..statusPending = Completer<SiteStatus>();
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(find.text('Linverse'), findsOneWidget);
    expect(find.byType(GateSpin), findsOneWidget);

    repo.statusPending!.complete((passwordSet: true, authed: false));
    await tester.settleGate();
    expect(find.text('输入访问密码进入'), findsOneWidget);
    expect(tester.getSize(find.byType(Image)), const Size(84, 84));
    expect(tester.getCenter(find.byType(Image)).dx, closeTo(195, 1));
    expect(tester.getSize(find.byType(TextField).first).width, 300);
    expect(tester.hints(), ['访问密码']);
    expect(find.text('进入'), findsOneWidget);
    expect(find.text('找回账号'), findsOneWidget);
    final editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    expect(editable.focusNode.hasFocus, isTrue);

    // 空密码点进入：原站静默不发请求、不报错
    await tester.tapGate('进入');
    expect(repo.calls.where((c) => c.startsWith('verify')), isEmpty);

    repo.verifyError = const GateFailure('密码不对，再试一次');
    await tester.fillGate(0, ' wrong ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.settleGate();
    expect(repo.calls, contains('verify:wrong'));
    expect(find.text('密码不对，再试一次'), findsOneWidget);
    expect(controller.phase, SiteGatePhase.open);
  });

  testWidgets('验证中 busy 禁用按钮，成功过门并初始化账号', (tester) async {
    final repo = FakeGateRepository()..verifyPending = Completer<void>();
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    await tester.fillGate(0, 'site-pw');
    await tester.tap(find.text('进入'));
    await tester.pump();
    expect(find.text('验证中…'), findsOneWidget);
    final button = tester.widget<TextButton>(
      find.ancestor(of: find.text('验证中…'), matching: find.byType(TextButton)),
    );
    expect(button.onPressed, isNull);

    repo.verifyPending!.complete();
    await tester.settleGate();
    expect(controller.phase, SiteGatePhase.pass);
    expect(controller.profileId, '42');
    expect(repo.calls, contains('create:我'));
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('找回账号三输入、空值文案、失败恢复本机原账号', (tester) async {
    final repo = FakeGateRepository();
    await repo.sessionStore.write('7', 'tok-7');
    repo.loginError = const GateFailure('账号 ID 或密码不正确', code: 'login_failed');
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    await tester.tapGate('找回账号');
    expect(find.text('找回账号：账号 ID 加账号密码登录'), findsOneWidget);
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .focusNode
          .hasFocus,
      isTrue,
    );
    expect(tester.hints(), ['访问密码', '账号 ID', '账号密码']);
    expect(find.text('用密码登录并切换'), findsOneWidget);
    expect(find.text('返回'), findsOneWidget);

    await tester.tapGate('用密码登录并切换');
    expect(find.text('请输入访问密码'), findsOneWidget);
    await tester.fillGate(0, 'site-pw');
    await tester.tapGate('用密码登录并切换');
    expect(find.text('请输入账号 ID 和账号密码'), findsOneWidget);

    await tester.fillGate(1, '9');
    await tester.fillGate(2, 'account-pw');
    await tester.tapGate('用密码登录并切换');
    expect(find.text('账号 ID 或密码不正确'), findsOneWidget);
    expect(controller.phase, SiteGatePhase.open);
    // 找回失败不清空本机原账号
    expect(await repo.sessionStore.rememberedProfileId(), '7');
    expect(await repo.sessionStore.profileToken('7'), 'tok-7');
    expect(await repo.sessionStore.profileToken('9'), isNull);

    await tester.tapGate('返回');
    expect(find.text('输入访问密码进入'), findsOneWidget);
    expect(tester.hints(), ['访问密码']);
  });

  testWidgets('找回账号成功登录并切换账号', (tester) async {
    final repo = FakeGateRepository();
    await repo.sessionStore.write('7', 'tok-7');
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    await tester.tapGate('找回账号');
    await tester.fillGate(0, 'site-pw');
    await tester.fillGate(1, '9');
    await tester.fillGate(2, 'account-pw');
    await tester.tapGate('用密码登录并切换');
    expect(controller.phase, SiteGatePhase.pass);
    expect(controller.profileId, '9');
    expect(await repo.sessionStore.read(), (profileId: '9', token: 'tok-9'));
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('本地记得没设密码直接放行，后台确认要密码再弹门', (tester) async {
    final repo = FakeGateRepository()..statusPending = Completer<SiteStatus>();
    final controller = _controller(repo, cachedPasswordSet: false);
    await tester.pumpGate(controller);
    expect(controller.phase, SiteGatePhase.pass);
    expect(find.text('随时问问题'), findsWidgets);

    repo.statusPending!.complete((passwordSet: true, authed: false));
    await tester.settleGate();
    expect(controller.phase, SiteGatePhase.open);
    expect(find.text('输入访问密码进入'), findsOneWidget);
  });

  testWidgets('2.5 秒兜底放行与后端连不上放行', (tester) async {
    final slow = FakeGateRepository()..statusPending = Completer<SiteStatus>();
    final slowController = _controller(
      slow,
      fallbackDelay: const Duration(milliseconds: 1000),
    );
    await tester.pumpGate(slowController);
    expect(slowController.phase, SiteGatePhase.loading);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.settleGate();
    expect(slowController.phase, SiteGatePhase.pass);

    final down = FakeGateRepository()
      ..statusError = const GateFailure('连不上后端服务，确认后端已启动');
    final downController = _controller(down);
    await tester.pumpGate(downController);
    expect(downController.phase, SiteGatePhase.pass);
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('记得 ID 没凭证：认领失败进账号问题屏，可重新认领', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false)
      ..claimError = const GateFailure(
        '迁移旧账号前，请先设置访问密码，再重新打开应用',
        code: 'legacy_claim_requires_site_password',
      );
    await repo.sessionStore.rememberProfileId('7');
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(find.text('账号验证出了问题'), findsOneWidget);
    expect(find.textContaining('这台设备记得账号 ID 7'), findsOneWidget);
    expect(find.text('迁移旧账号前，请先设置访问密码，再重新打开应用'), findsOneWidget);
    expect(find.text('重新认领本账号'), findsOneWidget);
    expect(find.text('新建一个账号'), findsOneWidget);
    expect(find.text('或者用账号密码登录'), findsOneWidget);
    expect(tester.hints(), ['已有账号 ID', '账号密码']);
    expect(find.text('验证并恢复账号'), findsOneWidget);
    expect(find.text('旧账号的数据不会丢：新建账号后，旧账号仍在。'), findsOneWidget);

    repo.claimError = null;
    await tester.tapGate('重新认领本账号');
    expect(controller.accountError, isNull);
    expect(controller.profileId, '7');
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('本机账号已不存在时藏起认领，可新建账号', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false)
      ..claimError = const GateFailure(
        '该账号不存在，可能是已删除的旧账号；请用账号 ID + 密码登录已有账号，或新建一个账号',
        code: 'profile_not_found',
      );
    await repo.sessionStore.rememberProfileId('7');
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(find.textContaining('这个账号在服务器上不存在'), findsOneWidget);
    expect(find.text('重新认领本账号'), findsNothing);

    await tester.tapGate('新建一个账号');
    expect(controller.accountError, isNull);
    expect(controller.profileId, '42');
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('凭证与账号不匹配进账号问题屏，账号密码恢复', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false)
      ..listResult = [_account('8')];
    await repo.sessionStore.write('7', 'tok-7');
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(find.text('账号凭证与当前账号不匹配，请检查本设备保存的账号信息'), findsOneWidget);

    await tester.tapGate('验证并恢复账号');
    expect(find.text('请输入账号 ID 和账号密码'), findsOneWidget);
    repo.loginError = const GateFailure('账号 ID 或密码不正确');
    await tester.fillGate(0, '8');
    await tester.fillGate(1, 'wrong');
    await tester.tapGate('验证并恢复账号');
    expect(find.text('账号 ID 或密码不正确'), findsOneWidget);
    expect(await repo.sessionStore.rememberedProfileId(), '7');

    repo.loginError = null;
    await tester.tapGate('验证并恢复账号');
    expect(controller.profileId, '8');
    expect(controller.accountError, isNull);
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('注册关闭屏：新设备建号被拒，可恢复已有账号', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false)
      ..createError = const GateFailure('站长暂未开放新账号注册', statusCode: 403);
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(controller.signupBlocked, isTrue);
    expect(find.text('Linverse'), findsOneWidget);
    expect(find.text('站长暂未开放新账号注册'), findsOneWidget);
    expect(tester.hints(), ['已有账号 ID', '账号密码']);

    await tester.fillGate(0, '7');
    await tester.fillGate(1, 'account-pw');
    await tester.tapGate('验证并恢复账号');
    expect(controller.signupBlocked, isFalse);
    expect(controller.profileId, '7');
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('need_site_password 弹回门，过门后回原路由', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false);
    await repo.sessionStore.write('7', 'tok-7');
    final controller = _controller(repo);
    await tester.pumpGate(controller, route: '/?tab=tools');
    expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);

    controller.lock();
    await tester.settleGate();
    expect(find.text('输入访问密码进入'), findsOneWidget);

    await tester.fillGate(0, 'site-pw');
    await tester.tapGate('进入');
    expect(controller.phase, SiteGatePhase.pass);
    expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
  });

  testWidgets('窄屏找回模式不溢出', (tester) async {
    final repo = FakeGateRepository();
    final controller = _controller(repo);
    await tester.pumpGate(controller, size: const Size(320, 640));
    await tester.tapGate('找回账号');
    expect(tester.takeException(), isNull);
    expect(find.text('用密码登录并切换'), findsOneWidget);
  });

  testWidgets('独立收藏路由不可达，未来邮箱登录路由保留', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(
        initialRoute: '/?tab=me&view=favorites',
        onGenerateInitialRoutes: AppRouter.initialRoutes,
        onGenerateRoute: AppRouter.generate,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('我的收藏'), findsNothing);
    expect(find.text('个人中心'), findsWidgets);

    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        initialRoute: '/login',
        onGenerateInitialRoutes: AppRouter.initialRoutes,
        onGenerateRoute: AppRouter.generate,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('密码登录'), findsOneWidget);
  });

  repositoryTests();
}

class _FakeTransport implements HttpTransport {
  final calls = <({String route, String? body})>[];
  final responses = <HttpTransportResponse>[];
  Object? failure;

  void reply(String body, [int status = 200]) {
    responses.add((
      statusCode: status,
      body: body,
      bytes: Uint8List.fromList(utf8.encode(body)),
      headers: const {},
    ));
  }

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    calls.add((route: '$method $uri', body: body));
    if (failure != null) throw failure!;
    return responses.removeAt(0);
  }
}

void repositoryTests() {
  test('站点门接口路径、字段与逐字错误', () async {
    final fake = _FakeTransport();
    final store = InMemoryProfileSessionStore();
    final client = HttpApiClient(
      transport: fake,
      headersProvider: () => profileAuthHeaders(store),
    );
    final auth = HttpAuthRepository(client, sessionStore: store);

    fake.reply('{"passwordSet":true,"authed":false}');
    expect(await auth.siteStatus(), (passwordSet: true, authed: false));
    expect(fake.calls.last.route, 'GET /api/site/status');

    fake.reply('{"error":"密码不对，再试一次"}', 401);
    await expectLater(
      auth.siteVerify('wrong'),
      throwsA(
        isA<GateFailure>().having((e) => e.message, 'message', '密码不对，再试一次'),
      ),
    );
    expect(fake.calls.last.route, 'POST /api/site/verify');
    expect(jsonDecode(fake.calls.last.body!), {'password': 'wrong'});

    fake.reply('{"error":"verify_locked","message":"密码试错太多次，请 15 分钟后再试"}', 429);
    await expectLater(
      auth.siteVerify('wrong'),
      throwsA(
        isA<GateFailure>().having(
          (e) => e.message,
          'message',
          '密码试错太多次，请 15 分钟后再试',
        ),
      ),
    );

    fake.reply('{"error":"login_failed","message":"账号 ID 或密码不正确"}', 401);
    await expectLater(
      auth.accountLogin('9', 'wrong'),
      throwsA(
        isA<GateFailure>().having((e) => e.message, 'message', '账号 ID 或密码不正确'),
      ),
    );
    expect(fake.calls.last.route, 'POST /api/profiles/login');
    expect(jsonDecode(fake.calls.last.body!), {'id': '9', 'password': 'wrong'});
    expect(await store.read(), isNull);

    fake.reply('{"id":9,"name":"我","authToken":"tok-9"}');
    expect((await auth.accountLogin('9', 'pw')).username, '9');
    expect(await store.read(), (profileId: '9', token: 'tok-9'));

    fake.reply('{"error":"need_site_password","message":"请先验证访问密码"}', 401);
    await expectLater(
      auth.claimProfileForGate('9'),
      throwsA(
        isA<GateFailure>()
            .having((e) => e.message, 'message', '请输入访问密码')
            .having((e) => e.needSitePassword, 'needSitePassword', isTrue),
      ),
    );
    expect(fake.calls.last.route, 'POST /api/profiles/9/claim');

    fake.reply('{"error":"站长暂未开放新账号注册"}', 403);
    await expectLater(
      auth.createProfileForGate('我'),
      throwsA(
        isA<GateFailure>()
            .having((e) => e.message, 'message', '站长暂未开放新账号注册')
            .having((e) => e.signupClosed, 'signupClosed', isTrue),
      ),
    );
    expect(fake.calls.last.route, 'POST /api/profiles');
    expect(jsonDecode(fake.calls.last.body!), {'name': '我'});

    fake.reply('[{"id":9,"name":"我"}]');
    expect((await auth.listProfilesForGate()).single.username, '9');

    fake.failure = StateError('offline');
    await expectLater(
      auth.siteStatus(),
      throwsA(
        isA<GateFailure>().having(
          (e) => e.message,
          'message',
          '连不上后端服务，确认后端已启动',
        ),
      ),
    );
  });

  test('生产装配：共用 client 回 need_site_password 弹门', () async {
    final fake = _FakeTransport()
      ..reply('{"error":"need_site_password","message":"请输入访问密码"}', 401);
    final store = InMemoryProfileSessionStore();
    await store.write('7', 'tok-7');
    final wiring = createProductionWiring(
      sessionStore: store,
      transport: fake,
      assistantTransport: (_) => throw StateError('不应发请求'),
    );
    await wiring.prime();
    await expectLater(wiring.profileRepository.loadStats(), throwsA(anything));
    expect(wiring.siteGate.phase, SiteGatePhase.open);
  });
}
