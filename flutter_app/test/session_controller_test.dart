import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/auth/repository.dart';
import 'package:linverse_app/auth/session_controller.dart';

Account _account(String id) => (username: id, email: '', nickname: '我');

class _FakeDataProfileRepository implements DataProfileRepository {
  @override
  final sessionStore = InMemoryProfileSessionStore();

  List<Account>? listResult;
  Object? listError;
  Object? provisionError;
  String createdId = '42';
  final calls = <String>[];

  @override
  Future<Account> provisionDataProfile(String name) async {
    calls.add('provision:$name');
    if (provisionError != null) throw provisionError!;
    await sessionStore.write(createdId, 'tok-$createdId');
    return _account(createdId);
  }

  @override
  Future<List<Account>> listProfiles() async {
    calls.add('list');
    if (listError != null) throw listError!;
    if (listResult != null) return listResult!;
    final session = await sessionStore.read();
    return session == null ? [] : [_account(session.profileId)];
  }
}

class _JsonTransport implements HttpTransport {
  _JsonTransport(this.responses);

  final List<HttpTransportResponse> responses;
  final requests = <({String method, Uri uri, String? body})>[];

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    requests.add((method: method, uri: uri, body: body));
    return responses.removeAt(0);
  }
}

HttpTransportResponse _jsonResponse(int status, Object body) {
  final text = jsonEncode(body);
  return (
    statusCode: status,
    body: text,
    bytes: Uint8List.fromList(utf8.encode(text)),
    headers: const {},
  );
}

Future<void> _pumpApp(
  WidgetTester tester,
  SessionController controller, {
  String route = '/',
}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    LinverseApp(
      key: UniqueKey(),
      initialRoute: route,
      session: controller,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

List<String?> _hints(WidgetTester tester) => [
  for (final field in tester.widgetList<TextField>(find.byType(TextField)))
    field.decoration?.hintText,
];

void main() {
  testWidgets('未登录直达登录页，不显示旧输入框或文案', (tester) async {
    final repository = _FakeDataProfileRepository();
    final controller = SessionController(repository);
    await _pumpApp(tester, controller);

    expect(controller.needsLogin, isTrue);
    expect(find.text('密码登录'), findsOneWidget);
    final accessPassword = ['访问', '密码'].join();
    expect(find.text('输入${accessPassword}进入'), findsNothing);
    expect(find.text(accessPassword), findsNothing);
    expect(_hints(tester), isNot(contains(accessPassword)));
  });

  testWidgets('已有数据会话进入主界面', (tester) async {
    final repository = _FakeDataProfileRepository();
    await repository.sessionStore.write('7', 'tok-7');
    final controller = SessionController(repository);
    await _pumpApp(tester, controller);

    expect(controller.needsLogin, isFalse);
    expect(controller.profileId, '7');
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('数据会话失效清理后回登录页', (tester) async {
    final repository = _FakeDataProfileRepository()..listResult = [_account('8')];
    await repository.sessionStore.write('7', 'tok-7');
    final controller = SessionController(repository);
    await _pumpApp(tester, controller);

    expect(controller.needsLogin, isTrue);
    expect(await repository.sessionStore.read(), isNull);
    expect(find.text('密码登录'), findsOneWidget);
  });

  testWidgets('need_profile_auth 清理会话后回登录页', (tester) async {
    final repository = _FakeDataProfileRepository()
      ..listError = const DataProfileFailure(
        '登录已过期',
        code: 'need_profile_auth',
        statusCode: 401,
      );
    await repository.sessionStore.write('7', 'tok-7');
    final controller = SessionController(repository);
    await _pumpApp(tester, controller);

    expect(controller.needsLogin, isTrue);
    expect(await repository.sessionStore.read(), isNull);
  });

  testWidgets('没有 validateAccount 时网络抖动不踢已登录用户', (tester) async {
    final repository = _FakeDataProfileRepository()
      ..listError = const DataProfileFailure(
        '连不上后端服务，确认后端已启动',
        code: 'network_error',
      );
    await repository.sessionStore.write('7', 'tok-7');
    final controller = SessionController(repository);
    await _pumpApp(tester, controller);

    expect(controller.needsLogin, isFalse);
    expect(controller.profileId, '7');
    expect(find.text('随时问问题'), findsWidgets);
  });

  testWidgets('validateAccount 存在且列表失败时回登录页', (tester) async {
    final repository = _FakeDataProfileRepository()
      ..listError = const DataProfileFailure('请求失败');
    await repository.sessionStore.write('7', 'tok-7');
    final controller = SessionController(
      repository,
      validateAccount: () async => true,
    );
    await _pumpApp(tester, controller);

    expect(controller.needsLogin, isTrue);
  });

  testWidgets('找回密码深链直达 recover 页', (tester) async {
    final controller = SessionController(_FakeDataProfileRepository());
    await _pumpApp(tester, controller, route: '/recover');

    expect(controller.needsLogin, isTrue);
    expect(find.text('找回密码'), findsWidgets);
    expect(find.text('输入注册邮箱，获取重置密码的验证码。'), findsOneWidget);
  });

  test('provisionDataProfile 成功、注册关闭与错误文案透传', () async {
    final transport = _JsonTransport([
      _jsonResponse(200, {'id': 9, 'name': '我', 'authToken': 'tok-9'}),
      _jsonResponse(403, {
        'error': 'signup_closed',
        'message': '站长暂未开放新账号注册',
      }),
      _jsonResponse(500, {'error': 'custom_error', 'message': '后端自定义失败'}),
    ]);
    final store = InMemoryProfileSessionStore();
    final client = HttpApiClient(
      transport: transport,
      headersProvider: () async => const {},
    );
    final repository = HttpAuthRepository(client, sessionStore: store);

    expect((await repository.provisionDataProfile('我')).username, '9');
    expect(await store.read(), (profileId: '9', token: 'tok-9'));

    await expectLater(
      repository.provisionDataProfile('我'),
      throwsA(
        isA<DataProfileFailure>()
            .having((error) => error.message, 'message', '站长暂未开放新账号注册')
            .having((error) => error.signupClosed, 'signupClosed', isTrue),
      ),
    );
    await expectLater(
      repository.provisionDataProfile('我'),
      throwsA(
        isA<DataProfileFailure>().having(
          (error) => error.message,
          'message',
          '后端自定义失败',
        ),
      ),
    );
  });
}
