import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/assistant/local_store.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';
import 'package:linverse_app/auth/repository.dart';

class _Fake implements HttpTransport {
  final calls = <({String route, String? body})>[];
  final responses = <String>[];

  void reply(Object? data) => responses.add(jsonEncode(data));

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    calls.add((route: '$method $uri', body: body));
    final text = responses.removeAt(0);
    return (
      statusCode: 200,
      body: text,
      bytes: Uint8List.fromList(utf8.encode(text)),
      headers: const <String, String>{},
    );
  }
}

void main() {
  late _Fake fake;
  late InMemoryProfileSessionStore session;
  late InMemoryLocalStore local;
  late HttpAssistantRepository repo;

  setUp(() async {
    fake = _Fake();
    session = InMemoryProfileSessionStore();
    await session.write('12', 'token');
    local = InMemoryLocalStore();
    repo = HttpAssistantRepository(
      transport: (_) => throw StateError('ask 不在本组测试'),
      profileId: () => '12',
      client: HttpApiClient(
        transport: fake,
        headersProvider: () => profileAuthHeaders(session),
      ),
      sessionStore: session,
      localStore: local,
    );
  });

  test('会话列表/新建/星标/批量删除对齐原站接口', () async {
    fake.reply([
      {'id': 3, 'title': '牛顿第一定律', 'favorite': true},
      {'id': 2, 'title': '', 'favorite': false},
    ]);
    final list = await repo.conversations();
    expect(list.map((c) => (c.id, c.title, c.starred)), [
      ('3', '牛顿第一定律', true),
      ('2', '新会话', false),
    ]);
    expect(fake.calls.last.route, 'GET /api/conversations?profileId=12');

    fake.reply({'id': 4, 'title': '新的对话'});
    expect((await repo.createConversation()).id, '4');
    expect(jsonDecode(fake.calls.last.body!), {'profileId': '12'});

    fake.reply({'id': 3, 'favorite': false});
    await repo.setStarred('3', false);
    expect(fake.calls.last.route, 'PATCH /api/conversations/3/favorite');
    expect(jsonDecode(fake.calls.last.body!), {
      'profileId': '12',
      'favorite': false,
    });

    fake.reply({'ok': true, 'deleted': 2});
    await repo.deleteConversations({'2', '3'});
    expect(fake.calls.last.route, 'POST /api/conversations/batch-delete');
    expect((jsonDecode(fake.calls.last.body!) as Map)['ids'], ['2', '3']);
  });

  test('历史消息 user/assistant 配对并带引用', () async {
    fake.reply({
      'id': 3,
      'title': '牛顿第一定律',
      'messages': [
        {'id': 10, 'role': 'user', 'content': '牛顿第一定律是什么'},
        {
          'id': 11,
          'role': 'assistant',
          'content': '一切物体总保持匀速直线运动状态或静止状态。',
          'metadata': {
            'kbRefs': [
              {
                'book': '物理必修第一册',
                'chapter': '第四章',
                'section': '第一节',
                'page_start': 80,
                'page_end': 80,
              },
            ],
          },
        },
        {'id': 12, 'role': 'user', 'content': '再讲讲惯性'},
      ],
    });
    final messages = await repo.messages('3');
    expect(messages, hasLength(2));
    expect(messages.first.question, '牛顿第一定律是什么');
    expect(messages.first.answer, contains('匀速直线'));
    expect(messages.first.citations.single.book, '物理必修第一册');
    expect(messages.last.question, '再讲讲惯性');
    expect(messages.last.answer, '');
  });

  test('收藏走原站 localStorage 键、指纹去重、可删', () async {
    fake.reply({
      'id': 3,
      'messages': [
        {'id': 10, 'role': 'user', 'content': '集合的定义是什么'},
        {'id': 11, 'role': 'assistant', 'content': '把研究对象统称为元素。'},
      ],
    });
    await repo.messages('3');
    await repo.favorite('3', '11');
    await repo.favorite('3', '11'); // 重复收藏不重复加
    final stored = jsonDecode(local.values['linverse.favs.12']!) as List;
    expect(stored, hasLength(1));
    expect(stored.single['q'], '集合的定义是什么');

    final favs = await repo.favorites();
    expect(favs.single.title, '集合的定义是什么');
    expect(favs.single.conversationId, '3');
    expect(favs.single.message.answer, contains('元素'));

    await repo.deleteFavorites({favs.single.id});
    expect(await repo.favorites(), isEmpty);
    await repo.favorite('3', favs.single.message.id);
    expect((await repo.favorites()).single.conversationId, '3');
    fake.reply({'id': 19});
    await repo.saveMistake('3', favs.single.message.id, subject: '数学');
    expect(
      jsonDecode(fake.calls.last.body!)['answerText'],
      favs.single.message.answer,
    );
  });

  test('旧收藏无会话也能取消后再收藏和存错题，不请求空会话', () async {
    await local.write(
      'linverse.favs.12',
      jsonEncode([
        {'id': 'old', 'q': '题', 'a': '答'},
      ]),
    );
    final fav = (await repo.favorites()).single;
    await repo.deleteFavorites({fav.id});
    await repo.favorite(fav.conversationId, fav.message.id);
    expect((await repo.favorites()).single.message.answer, '答');
    fake.reply({'id': 20});
    await repo.saveMistake(fav.conversationId, fav.message.id, subject: '数学');
    expect(jsonDecode(fake.calls.single.body!)['questionText'], '题');
  });

  test('存错题按引用书名推科目，推不出如实失败', () async {
    fake.reply({
      'id': 3,
      'messages': [
        {'id': 10, 'role': 'user', 'content': '牛顿第一定律是什么'},
        {
          'id': 11,
          'role': 'assistant',
          'content': '惯性定律。',
          'metadata': {
            'kbRefs': [
              {'book': '物理必修第一册', 'page_start': 80, 'page_end': 80},
            ],
          },
        },
        {'id': 12, 'role': 'user', 'content': '随便聊聊'},
        {'id': 13, 'role': 'assistant', 'content': '好。'},
      ],
    });
    await repo.messages('3');
    fake.reply({'id': 99});
    await repo.saveMistake('3', '11');
    expect(fake.calls.last.route, 'POST /api/mistakes');
    final body = jsonDecode(fake.calls.last.body!) as Map;
    expect(body['subject'], '物理');
    expect(body['questionText'], '牛顿第一定律是什么');
    expect(body['mastered'], false);

    await expectLater(
      repo.saveMistake('3', '13'),
      throwsA(AssistantFailure.failed),
    );
    expect(repo.lastErrorMessage, '请先选择科目');
  });

  test('我的模型四行，自定义名按接口地址推断/本地优先', () async {
    fake.reply({'aiEndpoint': 'https://open.bigmodel.cn/api/paas/v4'});
    var models = await repo.myModels();
    // 主名=有效模型名建议值，hint=供应商小字（原站 renderModelRow）。
    expect(models.map((m) => (m.id, m.name, m.hint)), [
      ('deepseek', 'deepseek-flash', 'DeepSeek'),
      ('gemini', 'gemini-2.0-flash', 'Gemini'),
      ('openai', 'gpt-4o-mini', 'OpenAI'),
      ('custom', '智谱', '智谱'),
    ]);

    local.values['linverse.customName'] = '我的智谱';
    models = await repo.myModels();
    expect(models.last.name, '我的智谱');
    expect(models.last.hint, '我的智谱');
  });

  test('未登录会话接口如实 unavailable', () async {
    await session.clear();
    final anon = HttpAssistantRepository(
      transport: (_) => throw StateError('unused'),
      profileId: () => null,
      client: HttpApiClient(transport: fake),
      sessionStore: session,
      localStore: local,
    );
    await expectLater(
      anon.conversations(),
      throwsA(AssistantFailure.unavailable),
    );
    await expectLater(anon.favorites(), throwsA(AssistantFailure.unavailable));
  });
}
