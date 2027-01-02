import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/api_client.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/auth/repository.dart';
import 'package:linverse_app/briefing/repository.dart';
import 'package:linverse_app/dictionary/repository.dart';
import 'package:linverse_app/kb/repository.dart';
import 'package:linverse_app/tools/repository.dart';

// 工具/词典/知识库/早报真实仓储：假传输验接口路径与字段映射，
// 不冒充正式后端联调（正式站不动）。

class _Fake implements HttpTransport {
  final calls = <({String method, String uri, String? body})>[];
  final replies = <(int, Object)>[];

  void reply(Object data, [int status = 200]) => replies.add((status, data));

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    calls.add((method: method, uri: uri.toString(), body: body));
    final (status, data) = replies.removeAt(0);
    final bytes = switch (data) {
      List<int>() => Uint8List.fromList(data),
      String() => Uint8List.fromList(utf8.encode(data)),
      _ => Uint8List.fromList(utf8.encode(jsonEncode(data))),
    };
    return (
      statusCode: status,
      body: utf8.decode(bytes, allowMalformed: true),
      bytes: bytes,
      headers: const <String, String>{},
    );
  }
}

void main() {
  late _Fake fake;
  late InMemoryProfileSessionStore store;
  late HttpApiClient client;

  setUp(() async {
    fake = _Fake();
    store = InMemoryProfileSessionStore();
    await store.write('7', 'tok');
    client = HttpApiClient(
      config: const ApiConfig(baseUrl: 'https://example.test'),
      transport: fake,
      headersProvider: () => profileAuthHeaders(store),
    );
  });

  test('工具：错题/笔记列表映射与保存删除走原站接口', () async {
    final repo = HttpToolsRepository(client, sessionStore: store);
    fake.reply([
      {
        'id': 3,
        'subject': '数学',
        'questionText': '集合的定义是什么',
        'answerText': '一组对象的全体',
        'reason': '概念不清',
        'mastered': 1,
        'questionImageUrl': 'https://img/q.jpg',
        'created_at': '2026-12-28T10:00:00Z',
      },
    ]);
    final mistakes = await repo.mistakes();
    expect(fake.calls.last.uri, contains('/api/mistakes?profileId=7'));
    expect(mistakes.single.question, '集合的定义是什么');
    expect(mistakes.single.mastered, isTrue);
    expect(mistakes.single.imageUrl, 'https://img/q.jpg');

    fake.reply([
      {
        'id': 5,
        'title': '牛顿第一定律',
        'content': '惯性定律',
        'tags': '["物理"]',
        'images': '["https://img/n.jpg"]',
        'pinned': true,
        'archived': 0,
        'color': '#ffffff',
      },
    ]);
    final notes = await repo.notes();
    expect(fake.calls.last.uri, endsWith('&archived='));
    fake.reply([
      {'id': 9, 'archived': true},
    ]);
    expect(
      (await repo.notes(q: 'a&b', tag: '物理', archived: true)).single.archived,
      isTrue,
    );
    expect(
      Uri.parse(fake.calls.last.uri).queryParameters,
      containsPair('q', 'a&b'),
    );
    expect(
      Uri.parse(fake.calls.last.uri).queryParameters,
      containsPair('tag', '物理'),
    );
    expect(fake.calls.last.uri, endsWith('&archived=1'));
    expect(notes.single.tags, ['物理']);
    expect(notes.single.imageUrls, ['https://img/n.jpg']);

    fake.reply({'id': 9});
    await repo.save(
      const Mistake(
        subject: '物理',
        question: '牛顿第一定律',
        answer: '惯性',
        reason: '',
      ),
    );
    expect(fake.calls.last.method, 'POST');
    expect(fake.calls.last.uri, endsWith('/api/mistakes'));
    expect(jsonDecode(fake.calls.last.body!)['questionText'], '牛顿第一定律');

    fake.reply({'ok': true});
    await repo.delete(Book.notes, '5');
    expect(fake.calls.last.method, 'DELETE');
    expect(fake.calls.last.uri, contains('/api/notes/5?profileId=7'));
  });

  test('词典：在线查词映射、生词加入/复习/跳过分流', () async {
    final repo = HttpDictionaryRepository(client, sessionStore: store);
    fake.reply({
      'word': 'demand',
      'phonetic': '/dɪˈmɑːnd/',
      'meanings': [
        {
          'pos': 'noun',
          'zh': '需求',
          'en': 'a need',
          'examples': [
            {'en': 'Demand grows.', 'zh': '需求增长。'},
          ],
        },
      ],
      'examples': <String>[],
      'synonyms': <String>[],
    });
    final entry = await repo.lookup('demand', DictionarySource.online);
    expect(fake.calls.last.uri, contains('/api/dictionary?'));
    expect(fake.calls.last.uri, contains('profileId=7'));
    expect(entry!.definition, contains('需求'));
    expect(entry.example, contains('Demand grows.'));

    fake.reply([
      {
        'id': 11,
        'word': 'demand',
        'phonetic': '/dɪˈmɑːnd/',
        'meaning': '需求',
        'intervalDays': 3,
        'nextReview': '2026-12-29',
      },
    ]);
    final words = await repo.vocabulary();
    expect(words.single.id, '11');
    expect(words.single.level, 1);

    // 跳过：level 不变、due 明天
    fake.reply({'id': 11, 'word': 'demand', 'meaning': '需求'});
    await repo.save(
      VocabularyWord(
        words.single.entry,
        DateTime.now().add(const Duration(days: 1)),
        level: words.single.level,
        id: '11',
      ),
    );
    expect(fake.calls.last.uri, contains('/api/vocabulary/11/skip'));

    // 答错：due 只推 10 分钟
    fake.reply({'id': 11, 'word': 'demand', 'meaning': '需求'});
    await repo.save(words.single.rate(false, DateTime.now()));
    expect(fake.calls.last.uri, contains('/api/vocabulary/11/review'));
    expect(jsonDecode(fake.calls.last.body!)['known'], isFalse);
  });

  test('知识库：同源 PDF 在交给 blob worker 前解析为绝对 URI', () async {
    const book = '人教版高中语文必修上册';
    final source = HttpPdfSource(HttpApiClient(transport: fake), book);
    expect(source.uri.hasScheme, isFalse);
    final opened = await source.openUri();
    expect(opened.uri!.isAbsolute, isTrue);
    expect(opened.uri, Uri.base.resolveUri(source.uri));
    expect(opened.uri!.queryParameters['book'], book);
    expect(fake.calls, isEmpty);
  });

  test('知识库：PDF 打开使用同源 Range 数据源而不是整本 load', () async {
    final repo = HttpKbRepository(client);
    fake.reply({
      'books': [
        {'book': '人教A版高中数学必修第一册', 'chunks': 100},
        {'book': '不存在的书', 'chunks': 1},
      ],
    });
    final books = await repo.books();
    expect(books, hasLength(2));
    expect(books.first.pages, 259);
    expect(books.last.title, '不存在的书');
    expect(books.last.pages, 0);
    final source = books.first.source as HttpPdfSource;
    final opened = await source.openUri();
    expect(opened.uri, source.uri);
    expect(opened.uri!.isAbsolute, isTrue);
    expect(opened.uri.toString(), contains('/api/kb/pdf?book='));
    expect(opened.preferRangeAccess, isTrue);
    expect(opened.headers?['x-profile-id'], '7');
    expect(opened.headers?['x-profile-token'], 'tok');
    expect(fake.calls, hasLength(1));
  });

  test('早报：最新一期与汕头看板映射、无数据回 null', () async {
    final repo = HttpBriefingRepository(client);
    fake.reply({
      'date': '2026-12-29',
      'title': '每日早报',
      'sections': [
        {
          'name': 'AI',
          'items': [
            {
              'title': '标题一',
              'body': '正文一',
              'source_name': '来源',
              'source_url': 'https://example.test',
            },
          ],
        },
      ],
    });
    final briefing = await repo.latestBriefing();
    expect(briefing!.sections.single.items.single.title, '标题一');

    fake.reply({
      'date': '2026-12-28',
      'payload': {
        'date': '2026-12-28',
        'weekday': '周日',
        'foot': '页脚',
        'hero': {'place': '汕头', 'condition': '晴', 'temp_c': 20, 'sub': '适合出门'},
        'tiles': <Object>[],
        'forecast': <Object>[],
        'advice': <Object>[],
      },
    });
    final board = await repo.latestShantouBoard();
    expect(board!.hero!.place, '汕头');
    expect(board.weekday, '周日');

    fake.reply('null');
    expect(await repo.latestBriefing(), isNull);
  });
}
