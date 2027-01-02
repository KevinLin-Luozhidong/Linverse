import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/api_client.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/auth/email_repository.dart';
import 'package:linverse_app/auth/repository.dart';

class _Fake implements HttpTransport {
  final calls = <({String route, Map<String, String> headers, String? body})>[];
  final responses = <HttpTransportResponse>[];
  final failures = <ApiError>[];
  void reply(String body, [int status = 200]) => responses.add((
    statusCode: status,
    body: body,
    bytes: Uint8List.fromList(utf8.encode(body)),
    headers: const {},
  ));
  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    calls.add((route: '$method $uri', headers: headers, body: body));
    if (failures.isNotEmpty) throw failures.removeAt(0);
    return responses.removeAt(0);
  }
}

void main() {
  late _Fake fake;
  late InMemoryProfileSessionStore store;
  late EmailAuthRepository repo;
  setUp(() {
    fake = _Fake();
    store = InMemoryProfileSessionStore();
    repo = EmailAuthRepository(
      HttpApiClient(transport: fake),
      sessionStore: store,
    );
  });

  test('密码登录走 /email-auth/login/password 并存会话', () async {
    fake.reply(
      '{"account":{"username":"Alice_1","email":"a@example.com","nickname":null},"sessionToken":"tok"}',
    );
    await repo.loginWithPassword((
      kind: IdentifierKind.username,
      identifier: ' Alice_1 ',
      password: 'correct horse 9',
      remember: true,
    ));
    expect(fake.calls.single.route, contains('/api/email-auth/login/password'));
    expect(jsonDecode(fake.calls.single.body!)['identifier'], 'Alice_1');
    expect((await store.read())?.token, 'tok');
  });

  for (final code in ['timeout', 'network_error']) {
    testWidgets('读取账号在 $code 映射前重试一次', (tester) async {
      await store.write('', '');
      fake.failures.add(ApiError(code));
      fake.reply('{"account":{"username":"","email":"","nickname":null}}');
      final account = repo.currentAccount();
      await tester.pump();
      expect(fake.calls.single.route, 'GET /api/email-auth/me');
      await tester.pump(const Duration(milliseconds: 800));
      expect(await account, isNotNull);
      expect(fake.calls, hasLength(2));
    });
  }

  testWidgets('账号读取重试仍失败保留 unknown，不再请求', (tester) async {
    await store.write('', '');
    fake.failures.addAll([
      const ApiError('timeout'),
      const ApiError('network_error'),
    ]);
    final result = expectLater(
      repo.currentAccount(),
      throwsA(
        isA<AuthFailure>().having(
          (error) => error.code,
          'code',
          AuthError.unknown,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    await result;
    expect(fake.calls, hasLength(2));
  });

  testWidgets('等待重试期间已登出，不再请求旧账号', (tester) async {
    await store.write('', '');
    fake.failures.add(const ApiError('timeout'));
    final result = expectLater(
      repo.currentAccount(),
      throwsA(isA<AuthFailure>()),
    );
    await tester.pump();
    await store.clear();
    await tester.pump(const Duration(milliseconds: 800));
    await result;
    expect(fake.calls, hasLength(1));
  });

  test('凭证、过期、响应格式错误不重试，映射和清理规则不变', () async {
    await store.write('', '');
    for (final (code, expected) in [
      ('credentials', AuthError.credentials),
      ('invalid_response', AuthError.unknown),
    ]) {
      fake.reply('{"error":"$code"}', 400);
      await expectLater(
        repo.currentAccount(),
        throwsA(
          isA<AuthFailure>().having((error) => error.code, 'code', expected),
        ),
      );
      expect(fake.calls, hasLength(1));
      fake.calls.clear();
    }
    fake.reply('{"error":"expired"}', 401);
    expect(await repo.currentAccount(), isNull);
    expect(fake.calls, hasLength(1));
    expect(await store.read(), isNull);
  });

  test('默认关闭 503 如实映射 unavailable', () async {
    fake.reply('{"error":"unavailable","message":"账号服务尚未接入。"}', 503);
    await expectLater(
      repo.sendLoginCode('a@example.com'),
      throwsA(
        isA<AuthFailure>().having((e) => e.code, 'code', AuthError.unavailable),
      ),
    );
  });

  test('错误码映射 credentials/code/username_taken/throttled', () async {
    for (final (code, expected) in [
      ('credentials', AuthError.credentials),
      ('code', AuthError.code),
      ('username_taken', AuthError.usernameTaken),
      ('throttled', AuthError.throttled),
      ('signup_closed', AuthError.signupClosed),
    ]) {
      fake.reply('{"error":"$code","message":"x"}', 400);
      await expectLater(
        repo.verifyRegistration((email: 'a@example.com', code: '123456', password: 'correct horse 9')),
        throwsA(isA<AuthFailure>().having((e) => e.code, 'code', expected)),
      );
    }
  });

  test('注册三步路径与 verification 透传', () async {
    fake.reply('{"message":"如符合条件，验证码已发送。"}');
    await repo.startRegistration((
      email: 'a@example.com',
      password: 'correct horse 9',
    ));
    fake.reply('{"verification":"v123"}');
    final v = await repo.verifyRegistration((
      email: 'a@example.com',
      code: '123456',
      password: 'correct horse 9',
    ));
    expect(jsonDecode(fake.calls.last.body!)['password'], 'correct horse 9');
    expect(v, 'v123');
    fake.reply(
      '{"account":{"username":"Alice_1","email":"a@example.com","nickname":"小明"},'
      '"sessionToken":"tok2","message":"注册成功","requiresLogin":false}',
    );
    final result = await repo.finishRegistration((
      verification: v,
      username: 'Alice_1',
      nickname: '小明',
    ));
    expect(result.requiresLogin, false);
    expect(
      fake.calls.map((c) => c.route).join(' '),
      allOf(
        contains('/email-auth/register/start'),
        contains('/email-auth/register/verify'),
        contains('/email-auth/register/finish'),
      ),
    );
    expect((await store.read())?.profileId, 'Alice_1');
  });
}
