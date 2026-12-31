import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/assistant/local_store.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';
import 'package:linverse_app/auth/repository.dart';
import 'package:linverse_app/kb/repository.dart' show HttpPdfSource;
import 'package:linverse_app/platform/image_attachment.dart';

// C 线：HttpAssistantRepository 对原站 /api/ask 协议的契约测试。
// 传输层用假实现注入，只验仓储的请求体/SSE 解析/回落/失败分类，
// 不代表真实网络联调（真实传输由集成线按平台注入）。

typedef _Handler = AssistantHttpCall Function(AssistantHttpRequest request);

class _FakeTransport {
  _FakeTransport(this.handlers);

  final List<_Handler> handlers;
  final requests = <AssistantHttpRequest>[];
  var aborts = 0;

  AssistantHttpCall call(AssistantHttpRequest request) {
    requests.add(request);
    final handler = handlers.removeAt(0);
    final inner = handler(request);
    return AssistantHttpCall(
      response: inner.response,
      abort: () {
        aborts++;
        inner.abort();
      },
    );
  }

  Map<String, Object?> jsonBody(int index) =>
      (jsonDecode(utf8.decode(requests[index].body)) as Map)
          .cast<String, Object?>();
}

AssistantHttpCall _respond(int status, List<List<int>> chunks) =>
    AssistantHttpCall(
      response: Future.value(
        AssistantHttpResponse(
          statusCode: status,
          body: Stream.fromIterable(chunks),
        ),
      ),
      abort: () {},
    );

AssistantHttpCall _sse(String text, {int status = 200}) =>
    _respond(status, [utf8.encode(text)]);

AssistantHttpCall _json(int status, Object body) =>
    _respond(status, [utf8.encode(jsonEncode(body))]);

String _event(String type, Object data) =>
    'event: $type\ndata: ${jsonEncode(data)}\n\n';

HttpAssistantRepository _repo(
  _FakeTransport transport, {
  String? profile = 'profile-1',
  Duration timeout = const Duration(seconds: 5),
  Duration idleTimeout = const Duration(seconds: 45),
}) => HttpAssistantRepository(
  transport: transport.call,
  profileId: () => profile,
  baseUrl: 'https://example.test/',
  headers: () => {'x-profile-id': 'profile-1', 'x-profile-token': 'tok'},
  timeout: timeout,
  idleTimeout: idleTimeout,
);

AssistantRequest _request({
  String question = '什么是光合作用？',
  ModelOption model = (id: 'zhipu', name: '智谱', hint: '不用填 Key'),
  String? conversationId,
  bool deepThinking = false,
  bool webSearch = false,
  ImageAttachment? attachment,
}) => AssistantRequest(
  question: question,
  model: model,
  conversationId: conversationId,
  deepThinking: deepThinking,
  webSearch: webSearch,
  attachment: attachment,
);

void main() {
  test('流式成功：SSE 分块/UTF-8 跨块/CRLF/partial 增量，done 映射引用', () async {
    final done = {
      'answer': '光合作用是植物制造有机物的过程。\n\n信息来源：https://example.com/a\nhttps://example.com/b',
      'thinkSeconds': 1.2,
      'conversationId': 'conv-1',
      'model': 'builtin',
      'notice': 'GPT 暂时用不了，这题用智谱回答',
      'kbRefs': [
        {
          'book': '人教版高中生物学必修1 分子与细胞',
          'chapter': '第五章',
          'section': '光合作用',
          'page_start': 97,
          'page_end': 99,
          'sourceNo': 2,
        },
        {
          'book': '人教版高中生物学必修1 分子与细胞',
          'chapter': '第五章',
          'section': '光合作用',
          'page_start': 97,
          'page_end': 99,
        },
      ],
      'citationStatus': 'verified',
      'kbCandidates': [
        {
          'book': '人教版高中生物学必修1 分子与细胞',
          'chapter': '第五章',
          'section': '细胞呼吸',
          'page_start': 90,
          'page_end': 90,
        },
      ],
    };
    final sse =
        ': keepalive\r\n'
        'event: status\r\ndata: {"text":"正在回答…"}\r\n\r\n'
        '${_event('token', {'text': '光合作用是'})}'
        '${_event('partial', {'text': '光合作用是植物制造'})}'
        'event: done\ndata: ${jsonEncode(done)}\n\n';
    final bytes = utf8.encode(sse);
    // 在多字节汉字中间切一刀，验 UTF-8 跨块拼接。
    final cut = bytes.indexOf(0xE5) + 1;
    final transport = _FakeTransport([
      (_) => _respond(200, [bytes.sublist(0, cut), bytes.sublist(cut)]),
    ]);
    final repo = _repo(transport);

    final events = await repo
        .ask(_request(conversationId: 'conv-1', deepThinking: true))
        .toList();

    expect(events.whereType<AssistantToken>().map((e) => e.text), [
      '光合作用是',
      '植物制造',
    ]);
    final result = events.whereType<AssistantDone>().single;
    expect(result.text, contains('信息来源：https://example.com/a'));
    expect(result.conversationId, 'conv-1');
    expect(result.messageId, startsWith('local:conv-1:'));
    expect(result.citations, hasLength(1));
    expect(result.citations.single.book, '人教版高中生物学必修1 分子与细胞');
    expect(result.citations.single.page, 97);
    expect(result.citations.single.pageEnd, 99);
    expect(result.citations.single.chapter, '第五章');
    expect(result.citations.single.section, '光合作用');
    expect(result.citations.single.sourceNo, 2);
    expect(result.citations.single.loc, '第五章 · 光合作用 · 第97–99页');
    expect(result.candidates.single.book, '人教版高中生物学必修1 分子与细胞');
    expect(result.candidates.single.loc, '第五章 · 细胞呼吸 · 第90页');
    expect(result.citationStatus, 'verified');
    expect(result.typewriter, isFalse);
    // status 事件原样上抛（原站 onStatus），done 标注字段贯通。
    expect(events.whereType<AssistantStatus>().map((e) => e.text), ['正在回答…']);
    expect(result.thinkSeconds, 1.2);
    expect(result.sources.map((e) => e.url), [
      'https://example.com/a',
      'https://example.com/b',
    ]);
    expect(repo.lastNotice, 'GPT 暂时用不了，这题用智谱回答');
    expect(result.toastFor(true), repo.lastNotice);

    final sent = transport.jsonBody(0);
    expect(
      transport.requests.single.uri.toString(),
      'https://example.test/api/ask',
    );
    expect(transport.requests.single.headers['x-profile-token'], 'tok');
    expect(sent['profileId'], 'profile-1');
    expect(sent['conversationId'], 'conv-1');
    expect(sent['model'], 'builtin');
    expect(sent['deepThink'], true);
    expect(sent['webSearch'], false);
    expect(sent['useKb'], true);
    expect(sent['stream'], true);
    expect(sent.containsKey('aiKey'), isFalse);
  });

  test('partial 覆盖发 Reset 清半截再续推，done 全文纠正', () async {
    final transport = _FakeTransport([
      (_) => _sse(
        '${_event('token', {'text': '旧说法'})}'
        '${_event('partial', {'text': '新说法全文'})}'
        '${_event('token', {'text': '继续'})}'
        '${_event('done', {'answer': '新说法全文继续。', 'conversationId': 'c2'})}',
      ),
    ]);
    final events = await _repo(transport).ask(_request()).toList();
    expect(events.whereType<AssistantToken>().map((e) => e.text), [
      '旧说法',
      '新说法全文',
      '继续',
    ]);
    expect(events.whereType<AssistantReset>(), hasLength(1));
    expect(events.whereType<AssistantDone>().single.text, '新说法全文继续。');
  });

  test('reset 后新词继续推，不冻结在旧半截', () async {
    final transport = _FakeTransport([
      (_) => _sse(
        '${_event('token', {'text': 'GPT 半截'})}'
        '${_event('reset', {})}'
        '${_event('token', {'text': '智谱新答'})}'
        '${_event('done', {'answer': '智谱新答。', 'conversationId': 'c2r'})}',
      ),
    ]);
    final events = await _repo(transport).ask(_request()).toList();
    expect(events.whereType<AssistantReset>(), hasLength(1));
    expect(events.whereType<AssistantToken>().map((e) => e.text), [
      'GPT 半截',
      '智谱新答',
    ]);
    expect(events.whereType<AssistantDone>().single.text, '智谱新答。');
  });

  test('心跳字节重置空闲超时，长静默不误杀', () async {
    Stream<List<int>> body() async* {
      yield utf8.encode(_event('token', {'text': '想'}));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      yield utf8.encode(': ping\n\n');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      yield utf8.encode(
        _event('done', {'answer': '想好了。', 'conversationId': 'c2h'}),
      );
    }

    final transport = _FakeTransport([
      (_) => AssistantHttpCall(
        response: Future.value(
          AssistantHttpResponse(statusCode: 200, body: body()),
        ),
        abort: () {},
      ),
    ]);
    final events = await _repo(
      transport,
      idleTimeout: const Duration(milliseconds: 70),
    ).ask(_request()).toList();
    expect(events.whereType<AssistantDone>().single.text, '想好了。');
    expect(transport.requests, hasLength(1));
  });

  test('常驻提示不回落，保留原站文案供诊断', () async {
    final transport = _FakeTransport([
      (_) => _sse(_event('error', {'message': '内置额度已用完，在设置里填自己的 Key 就可以继续提问'})),
    ]);
    final repo = _repo(transport);
    final events = await repo.ask(_request()).toList();
    expect(events.single, isA<AssistantError>());
    expect((events.single as AssistantError).failure, AssistantFailure.failed);
    expect(
      (events.single as AssistantError).message,
      '内置额度已用完，在设置里填自己的 Key 就可以继续提问',
    );
    expect(repo.lastErrorMessage, '内置额度已用完，在设置里填自己的 Key 就可以继续提问');
    expect(transport.requests, hasLength(1));
  });

  test('未收词流式失败回落整段 ask 一次', () async {
    final transport = _FakeTransport([
      (_) => _sse(_event('error', {'message': '流式回答失败'})),
      (_) => _json(200, {
        'answer': '整段回答。',
        'conversationId': 'c3',
        'searchError': 'quota',
      }),
    ]);
    const history = [
      {'role': 'user', 'content': '上个问题'},
    ];
    final events = await _repo(transport)
        .ask(
          AssistantRequest(
            question: '追问',
            model: builtInModels.options.first,
            historyMsgs: history,
            webSearch: true,
          ),
        )
        .toList();
    final done = events.whereType<AssistantDone>().single;
    expect(transport.jsonBody(0)['historyMsgs'], history);
    expect(transport.jsonBody(1)['historyMsgs'], history);
    expect(done.toastFor(true), '今日内置搜索次数已用完（每账号每天 20 次），这次按普通问答回的');
    expect(done.toastFor(false), isNull);
    expect(done.text, '整段回答。');
    expect(done.typewriter, isTrue);
    expect(transport.requests, hasLength(2));
    expect(transport.jsonBody(1).containsKey('stream'), isFalse);
  });

  test('已收词后断流报中断不回落', () async {
    final transport = _FakeTransport([
      (_) => _sse(_event('token', {'text': '答到一半'})),
    ]);
    final repo = _repo(transport);
    final events = await repo.ask(_request()).toList();
    expect(events.whereType<AssistantToken>().single.text, '答到一半');
    expect(
      (events.last as AssistantError).failure,
      AssistantFailure.interrupted,
    );
    expect(repo.lastErrorMessage, '回答中断了，只收到一部分，再问一次试试');
    expect(transport.requests, hasLength(1));
  });

  test('401 密码失效不回落', () async {
    final transport = _FakeTransport([
      (_) => _json(401, {'error': 'need_site_password'}),
    ]);
    final repo = _repo(transport);
    final events = await repo.ask(_request()).toList();
    expect((events.single as AssistantError).failure, AssistantFailure.failed);
    expect(repo.lastErrorMessage, '请输入访问密码');
    expect(transport.requests, hasLength(1));
  });

  test('HTTP 500 回落后仍失败，透传服务端 message 到诊断', () async {
    final transport = _FakeTransport([
      (_) => _json(500, {'error': 'server_error', 'message': '服务开小差了'}),
      (_) => _json(500, {'error': 'server_error', 'message': '服务开小差了'}),
    ]);
    final repo = _repo(transport);
    final events = await repo.ask(_request()).toList();
    expect((events.single as AssistantError).failure, AssistantFailure.failed);
    expect(repo.lastErrorMessage, '服务开小差了');
    expect(transport.requests, hasLength(2));
  });

  test('网络层失败未收词回落成功', () async {
    final transport = _FakeTransport([
      (_) => AssistantHttpCall(
        response: Future.error(StateError('socket closed')),
        abort: () {},
      ),
      (_) => _json(200, {'answer': '连上了。', 'conversationId': 'c4'}),
    ]);
    final events = await _repo(transport).ask(_request()).toList();
    expect(events.whereType<AssistantDone>().single.text, '连上了。');
  });

  test('profileId 缺失不发请求', () async {
    final transport = _FakeTransport([]);
    final repo = _repo(transport, profile: null);
    final events = await repo.ask(_request()).toList();
    expect((events.single as AssistantError).failure, AssistantFailure.failed);
    expect(repo.lastErrorMessage, 'profileId 必填');
    expect(transport.requests, isEmpty);
  });

  test('图片先上传再提问，只发图时用原站默认问句', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final attachment = ImageAttachment.fromFile((
      name: '题目.png',
      bytes: Uint8List.fromList(png),
    ));
    final transport = _FakeTransport([
      (_) => _json(200, {'url': 'https://files.test/q.png'}),
      (_) =>
          _sse(_event('done', {'answer': '图里是函数题。', 'conversationId': 'c5'})),
    ]);
    final events = await _repo(transport)
        .ask(_request(question: ' ', attachment: attachment))
        .toList();
    expect(events.whereType<AssistantDone>().single.text, '图里是函数题。');
    expect(transport.requests.first.uri.path, '/api/upload');
    expect(
      transport.requests.first.headers['Content-Type'],
      startsWith('multipart/form-data; boundary='),
    );
    expect(
      utf8.decode(transport.requests.first.body, allowMalformed: true),
      contains('name="file"; filename="题目.png"'),
    );
    final sent = transport.jsonBody(1);
    expect(sent['question'], '请讲讲这张图里的题目');
    expect(sent['imageUrl'], 'https://files.test/q.png');
    // 带图时后端自动切智谱，模型字段仍按所选行发送。
    expect(sent['model'], 'builtin');
  });

  test('上传失败不提问，走原站文案', () async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final attachment = ImageAttachment.fromFile((
      name: '题目.png',
      bytes: Uint8List.fromList(png),
    ));
    final transport = _FakeTransport([
      (_) => _json(500, {'error': 'x'}),
    ]);
    final repo = _repo(transport);
    final events = await repo
        .ask(_request(question: '看图', attachment: attachment))
        .toList();
    expect((events.single as AssistantError).failure, AssistantFailure.failed);
    expect(repo.lastErrorMessage, '图片上传失败');
    expect(transport.requests, hasLength(1));
  });

  test('取消订阅真 abort 且不回落', () async {
    final body = StreamController<List<int>>();
    final transport = _FakeTransport([
      (_) => AssistantHttpCall(
        response: Future.value(
          AssistantHttpResponse(statusCode: 200, body: body.stream),
        ),
        abort: () {},
      ),
    ]);
    final repo = _repo(transport);
    final sub = repo.ask(_request()).listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await sub.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(transport.aborts, greaterThanOrEqualTo(1));
    expect(transport.requests, hasLength(1));
    await body.close();
  });

  test('流式超时 abort 后回落整段', () async {
    final transport = _FakeTransport([
      (_) => AssistantHttpCall(
        response: Completer<AssistantHttpResponse>().future,
        abort: () {},
      ),
      (_) => _json(200, {'answer': '超时后整段回答。', 'conversationId': 'c6'}),
    ]);
    final repo = _repo(transport, timeout: const Duration(milliseconds: 50));
    final events = await repo.ask(_request()).toList();
    expect(events.whereType<AssistantDone>().single.text, '超时后整段回答。');
    expect(transport.aborts, greaterThanOrEqualTo(1));
  });

  test('done 空正文报中断不伪造成功', () async {
    final transport = _FakeTransport([
      (_) => _sse(_event('done', {'answer': '  ', 'conversationId': 'c7'})),
    ]);
    final repo = _repo(transport);
    final events = await repo.ask(_request()).toList();
    expect(
      (events.single as AssistantError).failure,
      AssistantFailure.interrupted,
    );
    expect(repo.lastErrorMessage, '刚才没收到回答，点重试');
    expect(transport.requests, hasLength(1));
  });

  test('其余接口仍 unavailable，不编假数据', () async {
    final repo = _repo(_FakeTransport([]));
    await expectLater(
      repo.conversations(),
      throwsA(AssistantFailure.unavailable),
    );
    await expectLater(repo.myModels(), throwsA(AssistantFailure.unavailable));
  });
  test('引用 pdf 按 KB_PDF 书名表构造真实源，表外暂无 PDF', () async {
    final session = InMemoryProfileSessionStore();
    await session.write('12', 'token');
    final calls = <String>[];
    final client = HttpApiClient(
      transport: _JsonFake(calls, [
        {
          'id': 3,
          'messages': [
            {'id': 10, 'role': 'user', 'content': '牛顿定律是什么'},
            {
              'id': 11,
              'role': 'assistant',
              'content': '惯性定律。\n信息来源：https://example.com/n',
              'metadata': {
                'kbRefs': [
                  {
                    'book': '人教版高中物理必修第一册',
                    'chapter': '第四章',
                    'section': '牛顿第一定律',
                    'page_start': 80,
                    'page_end': 82,
                  },
                  {'book': '某参考书', 'page_start': 1, 'page_end': 1},
                ],
                'kbCandidates': [
                  {'book': '人教版高中物理必修第二册', 'page_start': 0},
                ],
                'citationStatus': 'unverified',
              },
            },
          ],
        },
        {'id': 99},
      ]),
      headersProvider: () => profileAuthHeaders(session),
    );
    final repo = HttpAssistantRepository(
      transport: (_) => throw StateError('ask 不在本组'),
      profileId: () => '12',
      client: client,
      sessionStore: session,
      localStore: InMemoryLocalStore(),
    );
    final message = (await repo.messages('3')).single;
    final citation = message.citations.first;
    expect(citation.pdf, isNotNull);
    expect(citation.pdf!.offset, 5);
    expect(citation.pdf!.source, isA<HttpPdfSource>());
    expect(citation.pdf!.pdfPage(80), 85);
    expect(citation.lastBookPage, 127);
    expect(message.citations.last.pdf, isNull);
    expect(message.candidates.single.pdf, isNotNull);
    expect(message.candidates.single.loc, '前言');
    expect(message.citationStatus, 'unverified');
    expect(message.sources.single.url, 'https://example.com/n');

    // 手选科目真正落库（引用是物理，手选化学就存化学）。
    await repo.saveMistake('3', '11', subject: '化学');
    expect(calls, contains('subject=化学'));
    // 未选科目如实失败，不发请求。
    await expectLater(
      repo.saveMistake('3', '11', subject: '请选择科目'),
      throwsA(AssistantFailure.failed),
    );
    expect(repo.lastErrorMessage, '请先选择科目');
  });
}

class _JsonFake implements HttpTransport {
  _JsonFake(this.calls, this.responses);

  final List<String> calls;
  final List<Object?> responses;
  String? lastBody;

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    calls.add('$method $uri');
    lastBody = body;
    if (body != null && body.contains('化学')) {
      calls.add('subject=化学');
    }
    final text = jsonEncode(responses.removeAt(0));
    return (
      statusCode: 200,
      body: text,
      bytes: Uint8List.fromList(utf8.encode(text)),
      headers: const <String, String>{},
    );
  }
}
