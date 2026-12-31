import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/auth/email_repository.dart';
import 'package:linverse_app/auth/repository.dart';

class _Fake implements HttpTransport {
  final calls = <({String route, Map<String, String> headers, String? body})>[];
  final responses = <HttpTransportResponse>[];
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
