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
  Object? provisionError;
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
  Future<Account> provisionDataProfile(String name) async {
    calls.add('provision:$name');
    if (provisionError != null) throw provisionError!;
    await sessionStore.write(createdId, 'tok-$createdId');
    return _account(createdId);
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
  testWidgets('gate loading 后进访问密码门，门上没有找回账号', (tester) async {
    final repo = FakeGateRepository()..statusPending = Completer<SiteStatus>();
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(find.text('Linverse'), findsOneWidget);
    expect(find.byType(GateSpin), findsOneWidget);

    repo.statusPending!.complete((passwordSet: true, authed: false));
    await tester.settleGate();
    expect(find.text('输入访问密码进入'), findsOneWidget);
    expect(tester.getSize(find.byType(Image)), const Size(84, 84));
    expect(tester.hints(), ['访问密码']);
    expect(find.text('进入'), findsOneWidget);
    expect(find.text('找回账号'), findsNothing);
    final editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    expect(editable.focusNode.hasFocus, isTrue);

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

  testWidgets('验证中 busy 禁用按钮，已有会话过门进主界面', (tester) async {
    final repo = FakeGateRepository()..verifyPending = Completer<void>();
    await repo.sessionStore.write('7', 'tok-7');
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
    expect(controller.needsLogin, isFalse);
    expect(controller.profileId, '7');
    expect(repo.calls.where((c) => c.startsWith('provision')), isEmpty);
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('过门后没有会话走正常登录页，忘记密码走邮箱找回', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false);
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(controller.needsLogin, isTrue);
    expect(find.text('密码登录'), findsOneWidget);
    expect(find.text('验证码登录'), findsOneWidget);
    expect(find.text('忘记密码？'), findsOneWidget);
    expect(find.text('注册账号'), findsOneWidget);
    expect(find.text('找回账号'), findsNothing);
    expect(find.textContaining('账号 ID'), findsNothing);
    expect(repo.calls.where((c) => c.startsWith('provision')), isEmpty);

    await tester.tapGate('忘记密码？');
    expect(find.text('找回密码'), findsWidgets);
    expect(find.text('输入注册邮箱，获取重置密码的验证码。'), findsOneWidget);
  });

  testWidgets('登录成功刷新会话后进主界面', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false);
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(controller.needsLogin, isTrue);
    // 模拟正常登录成功后已开通数据会话。
    await repo.sessionStore.write('9', 'tok-9');
    await controller.refreshAfterLogin();
    await tester.settleGate();
    expect(controller.needsLogin, isFalse);
    expect(controller.profileId, '9');
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('本地记得没设密码直接放行，后台确认要密码再弹门', (tester) async {
    final repo = FakeGateRepository()..statusPending = Completer<SiteStatus>();
    await repo.sessionStore.write('7', 'tok-7');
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
    await slow.sessionStore.write('7', 'tok-7');
    final slowController = _controller(
      slow,
      fallbackDelay: const Duration(milliseconds: 1000),
    );
    await tester.pumpGate(slowController);
    expect(slowController.phase, SiteGatePhase.loading);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.settleGate();
    expect(slowController.phase, SiteGatePhase.pass);
    expect(find.text('随时问问题'), findsWidgets);

    final down = FakeGateRepository()
      ..statusError = const GateFailure('连不上后端服务，确认后端已启动');
    await down.sessionStore.write('7', 'tok-7');
    final downController = _controller(down);
    await tester.pumpGate(downController);
    expect(downController.phase, SiteGatePhase.pass);
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('会话与账号对不上清会话走登录页，不给恢复屏', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false)
      ..listResult = [_account('8')];
    await repo.sessionStore.write('7', 'tok-7');
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(controller.needsLogin, isTrue);
    expect(await repo.sessionStore.read(), isNull);
    expect(find.text('密码登录'), findsOneWidget);
    expect(find.text('账号验证出了问题'), findsNothing);
    expect(find.text('重新认领本账号'), findsNothing);
    expect(find.text('验证并恢复账号'), findsNothing);
  });

  testWidgets('校验会话纯网络抖动不踢回登录页', (tester) async {
    final repo = FakeGateRepository()
      ..status = (passwordSet: false, authed: false)
      ..listError = const GateFailure('连不上后端服务，确认后端已启动');
    await repo.sessionStore.write('7', 'tok-7');
    final controller = _controller(repo);
    await tester.pumpGate(controller);
    expect(controller.needsLogin, isFalse);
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
    expect(find.text('找回账号'), findsNothing);

    await tester.fillGate(0, 'site-pw');
    await tester.tapGate('进入');
    expect(controller.phase, SiteGatePhase.pass);
    expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
  });

  testWidgets('窄屏访问密码门不溢出', (tester) async {
    final repo = FakeGateRepository();
    final controller = _controller(repo);
    await tester.pumpGate(controller, size: const Size(320, 640));
    expect(tester.takeException(), isNull);
    expect(find.text('进入'), findsOneWidget);
  });

  testWidgets('独立收藏路由不可达，邮箱登录路由保留', (tester) async {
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
    expect(find.text('忘记密码？'), findsOneWidget);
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

    fake.reply('{"error":"站长暂未开放新账号注册"}', 403);
    await expectLater(
      auth.provisionDataProfile('我'),
      throwsA(
        isA<GateFailure>()
            .having((e) => e.message, 'message', '站长暂未开放新账号注册')
            .having((e) => e.signupClosed, 'signupClosed', isTrue),
      ),
    );
    expect(fake.calls.last.route, 'POST /api/profiles');
    expect(jsonDecode(fake.calls.last.body!), {'name': '我'});
    expect(await store.read(), isNull);

    fake.reply('{"id":9,"name":"我","authToken":"tok-9"}');
    expect((await auth.provisionDataProfile('我')).username, '9');
    expect(await store.read(), (profileId: '9', token: 'tok-9'));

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
      accountSessionStore: InMemoryProfileSessionStore(),
      transport: fake,
      assistantTransport: (_) => throw StateError('不应发请求'),
    );
    await wiring.prime();
    await expectLater(wiring.profileRepository.loadStats(), throwsA(anything));
    expect(wiring.siteGate.phase, SiteGatePhase.open);
  });
}
