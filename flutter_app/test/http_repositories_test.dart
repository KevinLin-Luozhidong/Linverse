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

Matcher _api(String code) =>
    isA<ApiError>().having((error) => error.code, 'code', code);

void main() {
  late _Fake fake;
  late InMemoryProfileSessionStore store;
  late HttpApiClient client;
  late HttpProfileRepository profile;
  const profiles = '[{"id":12,"name":"学习者","avatar_url":"/pic"}]';

  setUp(() {
    fake = _Fake();
    store = InMemoryProfileSessionStore();
    client = HttpApiClient(
      transport: fake,
      headersProvider: () => profileAuthHeaders(store),
    );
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

  test('统计、徽章、账号状态、打卡和资料', () async {
    await store.write('12', 'abc');
    fake
      ..reply(
        '{"streakDays":2.0,"checkinDays":7,"mistakeCount":5,"masteredMistakeCount":1,"noteCount":3,"wordCount":9,"recentCheckins":["2026-12-28",null]}',
      )
      ..reply('[{"id":"first-mistake","unlocked":true}]')
      ..reply(profiles)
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
    expect((state.id, state.avatarUrl), ('12', '/pic'));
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
      'POST /api/checkin',
      'GET /api/profiles',
    ]);
  });

  test('缺少统计字段按零处理', () async {
    await store.write('12', 'abc');
    fake.reply('{}');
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
