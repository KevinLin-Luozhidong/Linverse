import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/api_client.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/auth/repository.dart';
import 'package:linverse_app/profile/repository.dart' hide Profile;

typedef _Call = ({String route, Map<String, String> headers, String? body});

class _Fake implements HttpTransport {
  final calls = <_Call>[];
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
    calls.add((route: '$method $uri', headers: headers, body: body));
    if (failure != null) throw failure!;
    return responses.removeAt(0);
  }
}

Matcher _auth(AuthError code) =>
    throwsA(isA<AuthFailure>().having((error) => error.code, 'code', code));
Matcher _api(String code) =>
    isA<ApiError>().having((error) => error.code, 'code', code);

void main() {
  late _Fake fake;
  late InMemoryProfileSessionStore store;
  late HttpApiClient client;
  late HttpAuthRepository auth;
  late HttpProfileRepository profile;
  const login = (
    kind: IdentifierKind.username,
    identifier: ' 12 ',
    password: 'secret123',
    remember: false,
  );
  const signed = '{"id":12,"name":"学习者","authToken":"abc"}';
  const profiles = '[{"id":12,"name":"学习者","avatar_url":"/pic"}]';
  const change = (password: 'old', newPassword: 'newSecret');

  setUp(() {
    fake = _Fake();
    store = InMemoryProfileSessionStore();
    client = HttpApiClient(
      transport: fake,
      headersProvider: () => profileAuthHeaders(store),
    );
    auth = HttpAuthRepository(client, sessionStore: store);
    profile = HttpProfileRepository(client, sessionStore: store);
  });

  test('同源、绝对地址、路径前缀只拼一次', () {
    for (final base in [
      '',
      'https://example.org/',
      'https://example.org/api/',
    ]) {
      final api = HttpApiClient(
        config: ApiConfig(baseUrl: base),
        transport: fake,
      );
      for (final path in ['/stats?profileId=1', '/api/stats?profileId=1']) {
        expect(
          api.resolveUri(path).toString(),
          '${base.isEmpty ? '' : 'https://example.org'}/api/stats?profileId=1',
        );
      }
    }
  });

  test('JSON、合并请求头、204 与空响应', () async {
    await store.write('12', 'abc');
    fake
      ..reply('{"ok":true}')
      ..reply('', 204)
      ..reply('');
    expect(await client.patch('/item', body: {'name': '中文'}), {'ok': true});
    expect(fake.calls.single.body, '{"name":"中文"}');
    expect(fake.calls.single.headers, {
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      'x-profile-id': '12',
      'x-profile-token': 'abc',
    });
    expect(await client.delete('/item'), isNull);
    expect(await client.get('/item'), isNull);
    expect(fake.calls.last.headers.containsKey('Content-Type'), isFalse);
  });

  test('错误响应保留 HTTP 信息，区分无效 JSON、断网、超时与 SSE', () async {
    fake
      ..reply('{"error":"bad","message":"失败"}', 400)
      ..reply('html', 502)
      ..reply('html');
    await expectLater(
      client.get('/x'),
      throwsA(
        isA<HttpApiError>()
            .having((error) => error.statusCode, 'status', 400)
            .having((error) => error.code, 'code', 'bad')
            .having((error) => error.message, 'message', '失败')
            .having((error) => error.toString(), 'display', '失败'),
      ),
    );
    await expectLater(client.get('/x'), throwsA(_api('http_502')));
    await expectLater(client.get('/x'), throwsA(_api('invalid_response')));
    fake.failure = StateError('offline');
    await expectLater(client.get('/x'), throwsA(_api('network_error')));
    fake.failure = TimeoutException('slow');
    await expectLater(client.get('/x'), throwsA(_api('timeout')));
    await expectLater(client.ask({}), emitsError(_api('sse_not_implemented')));
  });

  test('数字账号登录写会话，读取时动态注入，退出只清本地', () async {
    expect(await auth.currentAccount(), isNull);
    expect(fake.calls, isEmpty);
    fake
      ..reply('{"id":12,"authToken":"abc"}')
      ..reply(profiles);
    await auth.loginWithPassword(login);
    expect(fake.calls.single.route, 'POST /api/profiles/login');
    expect(jsonDecode(fake.calls.single.body!), {
      'id': '12',
      'password': login.password,
    });
    expect(await store.read(), (profileId: '12', token: 'abc'));
    expect(await auth.currentAccount(), (
      username: '12',
      nickname: '学习者',
      email: '',
    ));
    expect(fake.calls.last.route, 'GET /api/profiles');
    expect(fake.calls.last.headers, {
      'Accept': 'application/json',
      'x-profile-id': '12',
      'x-profile-token': 'abc',
    });
    expect(await auth.logout(allDevices: true), (
      message: '已退出登录',
      requiresLogin: true,
    ));
    expect(await profileAuthHeaders(store), isEmpty);
    expect(fake.calls, hasLength(2));
  });

  test('站点门不清会话，账号 401 才清', () async {
    await store.write('12', 'abc');
    fake
      ..reply('{"error":"need_site_password"}', 401)
      ..reply('{"error":"profile_forbidden"}', 403)
      ..reply('{"error":"need_profile_auth"}', 401);
    await expectLater(auth.currentAccount(), _auth(AuthError.unknown));
    await expectLater(auth.currentAccount(), _auth(AuthError.unknown));
    expect(await auth.currentProfileId(), '12');
    expect(await auth.currentAccount(), isNull);
    expect(await store.read(), isNull);
  });

  test('登录错误、限流、关闭注册、缺凭证', () async {
    fake
      ..reply('{"error":"login_failed"}', 401)
      ..reply('{"error":"login_locked"}', 429)
      ..reply('{"error":"站长暂未开放新账号注册"}', 403)
      ..reply('{"id":12,"name":"学习者"}');
    await expectLater(
      auth.loginWithPassword(login),
      _auth(AuthError.credentials),
    );
    await expectLater(
      auth.loginWithPassword(login),
      _auth(AuthError.throttled),
    );
    await expectLater(auth.createAccount('名字'), _auth(AuthError.restricted));
    await expectLater(auth.loginWithPassword(login), _auth(AuthError.unknown));
    expect(await store.read(), isNull);
  });

  test('邮箱、用户名、验证码、注册、找回、换绑全部拒绝且零请求', () async {
    const email = 'test@example.org';
    for (final operation in <Future<void> Function()>[
      () => auth.loginWithPassword((
        kind: IdentifierKind.email,
        identifier: email,
        password: 'pw',
        remember: true,
      )),
      () => auth.loginWithPassword((
        kind: IdentifierKind.username,
        identifier: 'student',
        password: 'pw',
        remember: false,
      )),
      () => auth.loginWithCode((email: email, code: '', remember: false)),
      () => auth.sendLoginCode(email),
      () => auth.startRegistration((email: email, password: '')),
      () => auth.resendRegistrationCode(email),
      () => auth.verifyRegistration((email: email, code: '')),
      () => auth.finishRegistration((
        verification: '',
        username: '',
        nickname: null,
      )),
      () => auth.sendRecoveryCode(email),
      () => auth.resetPassword((email: email, code: '', password: '')),
      () => auth.changeUsername((username: '', password: '')),
      () => auth.sendOldEmailCode(''),
      () => auth.sendNewEmailCode((email: email, password: '')),
      () => auth.changeEmail((
        email: email,
        password: '',
        oldCode: '',
        newCode: '',
      )),
    ]) {
      await expectLater(operation(), _auth(AuthError.unavailable));
    }
    expect(fake.calls, isEmpty);
  });

  test('建号、认领、改显示名、密码状态', () async {
    fake
      ..reply(signed, 201)
      ..reply(signed)
      ..reply('{}')
      ..reply('{"passwordSet":true}');
    expect((await auth.createAccount('学习者')).username, '12');
    expect(await auth.currentProfileId(), '12');
    await store.clear();
    await auth.claimAccount('12');
    expect(await store.read(), (profileId: '12', token: 'abc'));
    await auth.renameAccount('新名字');
    expect(await auth.passwordStatus(), isTrue);
    expect(fake.calls.map((call) => call.route), [
      'POST /api/profiles',
      'POST /api/profiles/12/claim',
      'PUT /api/profiles/12',
      'GET /api/profiles/12/password-status',
    ]);
    expect(jsonDecode(fake.calls[2].body!), {'name': '新名字'});
  });

  test('改密必须有会话并传当前密码', () async {
    await expectLater(auth.changePassword(change), _auth(AuthError.expired));
    expect(fake.calls, isEmpty);
    await store.write('12', 'abc');
    fake
      ..reply('{"error":"当前密码不对"}', 400)
      ..reply('{"passwordSet":true}');
    await expectLater(
      auth.changePassword(change),
      _auth(AuthError.credentials),
    );
    expect(fake.calls.single.route, 'POST /api/profiles/12/set-password');
    expect(jsonDecode(fake.calls.single.body!), {
      'password': 'newSecret',
      'currentPassword': 'old',
    });
    expect(await auth.changePassword(change), (
      message: '密码已修改',
      requiresLogin: false,
    ));
  });

  test('统计、徽章、账号状态、打卡和资料', () async {
    await store.write('12', 'abc');
    fake
      ..reply(
        '{"streakDays":2.0,"checkinDays":7,"mistakeCount":5,"masteredMistakeCount":1,"noteCount":3,"wordCount":9,"recentCheckins":["2026-12-28",null]}',
      )
      ..reply('[{"id":"first-mistake","unlocked":true}]')
      ..reply(profiles)
      ..reply('{"passwordSet":false}')
      ..reply('{}')
      ..reply(profiles);
    final stats = await profile.loadStats();
    expect(
      [
        stats.streakDays,
        stats.checkinDays,
        stats.mistakeCount,
        stats.masteredMistakeCount,
        stats.noteCount,
        stats.wordCount,
      ],
      [2, 7, 5, 1, 3, 9],
    );
    expect(stats.recentCheckins, ['2026-12-28']);
    final badge = (await profile.loadBadges()).single;
    expect((badge.id, badge.unlocked), ('first-mistake', true));
    final state = await profile.loadAccountState();
    expect(
      (state.id, state.avatarUrl, state.passwordSet),
      ('12', '/pic', false),
    );
    await profile.checkin();
    expect(jsonDecode(fake.calls.last.body!), {'profileId': '12'});
    final data = await profile.load();
    expect((data.username, data.nickname, data.email), ('12', '学习者', ''));
    expect(data.report.accuracyPercent, isNull);
    expect(data.favorites, isEmpty);
    expect(fake.calls.map((call) => call.route), [
      'GET /api/stats?profileId=12',
      'GET /api/badges?profileId=12',
      'GET /api/profiles',
      'GET /api/profiles/12/password-status',
      'POST /api/checkin',
      'GET /api/profiles',
    ]);
  });

  test('密码状态失败仍显示头像，缺少统计字段按零处理', () async {
    await store.write('12', 'abc');
    fake
      ..reply(profiles)
      ..reply('', 503)
      ..reply('{}');
    final state = await profile.loadAccountState();
    expect(state.avatarUrl, '/pic');
    expect(state.passwordSet, isNull);
    expect((await profile.loadStats()).wordCount, 0);
  });

  test('无会话不请求任何个人数据', () async {
    for (final operation in <Future<void> Function()>[
      profile.load,
      profile.loadStats,
      profile.loadBadges,
      profile.loadAccountState,
      profile.checkin,
    ]) {
      await expectLater(operation(), throwsA(isA<ProfileUnavailable>()));
    }
    expect(fake.calls, isEmpty);
  });
}
