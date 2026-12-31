import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/api_client.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/assistant/http_transport.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';
import 'package:linverse_app/auth/repository.dart';

// 集成线：生产装配共用 store/client 的契约测试。
// 假传输只验接线（同一 store、同一 client、鉴权头流向），
// 原生流式传输另用本地 HttpServer 真分块验，不冒充正式后端联调。

class _FakeTransport implements HttpTransport {
  bool expired = false;
  final requests = <({String method, Uri uri, Map<String, String> headers})>[];

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    requests.add((method: method, uri: uri, headers: headers));
    final path = uri.path;
    if (expired) {
      return (statusCode: 400, body: '{"error":"expired"}', bytes: Uint8List(0), headers: const <String, String>{});
    }
    final Object data = switch (path) {
      '/api/email-auth/change-password' || '/api/email-auth/change-email' => {'message': '已退出登录', 'requiresLogin': true},
      '/api/email-auth/login/password' => {
        'account': {
          'username': 'Alice_1',
          'email': 'a@example.com',
          'nickname': '学习者',
        },
        'sessionToken': 'tok-account',
      },
      '/api/email-auth/me' => {
        'account': {
          'username': 'Alice_1',
          'email': 'a@example.com',
          'nickname': '学习者',
        },
      },
      '/api/email-auth/logout' => {'message': '已退出登录', 'requiresLogin': true},
      '/api/email-auth/data-profile' when method == 'POST' => {
        'id': 7,
        'name': '学习者',
        'userId': 'owner-7',
      },
      '/api/profiles' => [
        {'id': 7, 'name': '学习者', 'avatar_url': null},
      ],
      '/api/stats' => {
        'streakDays': 5,
        'checkinDays': 5,
        'mistakeCount': 23,
        'masteredMistakeCount': 9,
        'noteCount': 0,
        'wordCount': 0,
        'recentCheckins': <String>[],
      },
      '/api/diagnosis/subjects' => <Object>[],
      _ => throw StateError('unexpected $method $uri'),
    };
    final text = jsonEncode(data);
    return (
      statusCode: 200,
      body: text,
      bytes: Uint8List.fromList(utf8.encode(text)),
      headers: const <String, String>{},
    );
  }
}

void main() {
  test('无邮箱时隔离旧会话，只在首次登录绑定时发送迁移凭证', () async {
    final transport = _FakeTransport();
    final data = InMemoryProfileSessionStore();
    await data.write('7', 'old-token');
    final wiring = createProductionWiring(
      sessionStore: data,
      accountSessionStore: InMemoryProfileSessionStore(),
      transport: transport,
    );
    expect(await wiring.siteGate.validateAccount!(), isFalse);
    expect(await data.read(), isNull);
    await wiring.authRepository.loginWithPassword((
      kind: IdentifierKind.username,
      identifier: 'Alice_1',
      password: 'secret123',
      remember: false,
    ));
    expect(transport.requests.first.headers['x-profile-token'], isNull);
    expect(transport.requests.last.headers['x-profile-token'], 'old-token');
    expect(transport.requests.last.headers['x-session-token'], 'tok-account');
    expect(await data.read(), (profileId: '7', token: 'email:tok-account'));
  });

  test('启动校验邮箱、替换不匹配的数据会话，过期清双会话', () async {
    final transport = _FakeTransport();
    final data = InMemoryProfileSessionStore();
    final account = InMemoryProfileSessionStore();
    await data.write('9', 'email:old');
    await account.write('Alice_1', 'tok-account');
    final wiring = createProductionWiring(sessionStore: data, accountSessionStore: account, transport: transport);
    expect(await wiring.siteGate.validateAccount!(), isTrue);
    expect(await data.read(), (profileId: '7', token: 'email:tok-account'));
    transport.expired = true;
    expect(await wiring.siteGate.validateAccount!(), isFalse);
    expect(await account.read(), isNull);
    expect(await data.read(), isNull);
    expect(wiring.siteGate.needsLogin, isTrue);
  });

  test('改密、换绑和清空后回登录页并清双会话', () async {
    for (final operation in ['password', 'email', 'wipe']) {
      final data = InMemoryProfileSessionStore();
      final account = InMemoryProfileSessionStore();
      await data.write('7', 'email:tok-account');
      await account.write('Alice_1', 'tok-account');
      final wiring = createProductionWiring(sessionStore: data, accountSessionStore: account, transport: _FakeTransport());
      if (operation == 'password') {
        await wiring.authRepository.changePassword((password: 'old password', newPassword: 'new password'));
      } else if (operation == 'email') {
        await wiring.authRepository.changeEmail((password: 'password', email: 'b@example.com', oldCode: '123456', newCode: '654321'));
      } else {
        await wiring.profileRepository.clearSession();
      }
      expect(wiring.siteGate.needsLogin, isTrue);
      expect(await data.read(), isNull);
      expect(await account.read(), isNull);
    }
  });
  test('共用 store、三仓储共用 client：登录后统计/查漏/助手都带同一账号头', () async {
    final transport = _FakeTransport();
    final assistantRequests = <AssistantHttpRequest>[];
    final wiring = createProductionWiring(
      sessionStore: InMemoryProfileSessionStore(),
      accountSessionStore: InMemoryProfileSessionStore(),
      transport: transport,
      assistantTransport: (request) {
        assistantRequests.add(request);
        final sse =
            'event: token\ndata: {"text":"你好"}\n\n'
            'event: done\ndata: ${jsonEncode({'answer': '你好', 'conversationId': 'c1'})}\n\n';
        return AssistantHttpCall(
          response: Future.value(
            AssistantHttpResponse(
              statusCode: 200,
              body: Stream.value(utf8.encode(sse)),
            ),
          ),
          abort: () {},
        );
      },
      config: const ApiConfig(baseUrl: 'https://example.test/api/'),
    );
    await wiring.prime();

    // 未登录：助手同步快照为空，不发请求直接失败。
    expect(wiring.store.profileId, isNull);
    final denied = await wiring.assistantRepository
        .ask(
          const AssistantRequest(
            question: 'hi',
            model: (id: 'zhipu', name: '智谱', hint: '不用填 Key'),
          ),
        )
        .toList();
    expect(denied.whereType<AssistantError>(), hasLength(1));
    expect(assistantRequests, isEmpty);

    await wiring.authRepository.loginWithPassword((
      kind: IdentifierKind.username,
      identifier: 'Alice_1',
      password: 'secret123',
      remember: false,
    ));
    // 邮箱登录后开通数据会话写进共用 store，同步快照立刻可见。
    expect(wiring.store.profileId, '7');
    expect(wiring.store.authHeaders, {
      'x-profile-id': '7',
      'x-profile-token': 'email:tok-account',
    });

    final stats = await wiring.profileRepository.loadStats();
    expect(stats.streakDays, 5);
    final subjects = await wiring.diagnosisRepository.subjects();
    expect(subjects, isEmpty);
    // 统计与查漏都经同一 client，请求带同一账号头。
    for (final path in ['/api/stats', '/api/diagnosis/subjects']) {
      final request = transport.requests.lastWhere((r) => r.uri.path == path);
      expect(request.headers['x-profile-id'], '7', reason: path);
      expect(request.headers['x-profile-token'], 'email:tok-account', reason: path);
    }

    final events = await wiring.assistantRepository
        .ask(
          const AssistantRequest(
            question: '什么是光合作用？',
            model: (id: 'zhipu', name: '智谱', hint: '不用填 Key'),
          ),
        )
        .toList();
    expect(events.whereType<AssistantDone>(), hasLength(1));
    final ask = assistantRequests.single;
    // baseUrl 带 /api/ 后缀时助手不拼成 /api/api/ask。
    expect(ask.uri.toString(), 'https://example.test/api/ask');
    expect(ask.headers['x-profile-id'], '7');
    expect(ask.headers['x-profile-token'], 'email:tok-account');
    expect(jsonDecode(utf8.decode(ask.body))['profileId'], '7');

    // 登出清共用 store，助手快照同步失效，再问也不发请求。
    await wiring.authRepository.logout(allDevices: false);
    expect(wiring.siteGate.needsLogin, isTrue);
    expect(wiring.store.profileId, isNull);
    expect(wiring.store.authHeaders, isEmpty);
    final afterLogout = await wiring.assistantRepository
        .ask(
          const AssistantRequest(
            question: 'hi',
            model: (id: 'zhipu', name: '智谱', hint: '不用填 Key'),
          ),
        )
        .toList();
    expect(afterLogout.whereType<AssistantError>(), hasLength(1));
    expect(assistantRequests, hasLength(1));
  });

  test('prime 预热持久会话：助手同步快照一开始就有账号', () async {
    final inner = InMemoryProfileSessionStore();
    await inner.write('7', 'tok-7');
    final wiring = createProductionWiring(
      sessionStore: inner,
      accountSessionStore: InMemoryProfileSessionStore(),
      transport: _FakeTransport(),
      assistantTransport: (_) => throw StateError('不应发请求'),
    );
    expect(wiring.store.profileId, isNull);
    await wiring.prime();
    expect(wiring.store.profileId, '7');
    expect(wiring.store.authHeaders['x-profile-token'], 'tok-7');
  });

  test('原生流式传输：分块逐块到达，仅 abort / 仅取消订阅都真断', () async {
    // 原始 socket 服务端 + 闸门同步，不靠时间窗口：第一块发出后
    // 等测试放行；客户端断连由 socket 的 done/error 直接观察。
    final gates = <Completer<void>>[];
    final serverDisconnect = <Future<Object?>>[];
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close());
    server.listen((socket) {
      final gate = Completer<void>();
      gates.add(gate);
      final disconnected = Completer<Object?>();
      serverDisconnect.add(disconnected.future);
      var buffer = '';
      var responded = false;
      socket.listen(
        (data) async {
          buffer += utf8.decode(data);
          if (responded || !buffer.contains('\r\n\r\n')) return;
          responded = true;
          String chunk(String text) =>
              '${utf8.encode(text).length.toRadixString(16)}\r\n$text\r\n';
          socket.write(
            'HTTP/1.1 200 OK\r\n'
            'Content-Type: text/event-stream\r\n'
            'Transfer-Encoding: chunked\r\n\r\n'
            '${chunk('event: token\ndata: {"text":"一"}\n\n')}',
          );
          await socket.flush();
          await gate.future;
          try {
            socket.write(chunk('event: token\ndata: {"text":"二"}\n\n'));
            await socket.flush();
          } catch (_) {}
        },
        onError: (Object e) {
          if (!disconnected.isCompleted) disconnected.complete(e);
        },
        onDone: () {
          if (!disconnected.isCompleted) {
            disconnected.complete('socket closed by peer');
          }
        },
      );
    });

    final transport = createAssistantHttpTransport();
    final uri = Uri.parse('http://127.0.0.1:${server.port}/api/ask');
    AssistantHttpCall start() => transport(
      AssistantHttpRequest(
        uri: uri,
        headers: const {'Content-Type': 'application/json'},
        body: utf8.encode('{}'),
      ),
    );

    // 场景 A：只 abort，不取消订阅。输出流必须以错误收尾，
    // 服务端必须观察到连接终止，第二块永不到达。
    final callA = start();
    final responseA = await callA.response;
    expect(responseA.statusCode, 200);
    final chunksA = <String>[];
    final endedA = Completer<Object?>();
    responseA.body.listen(
      (chunk) => chunksA.add(utf8.decode(chunk)),
      onError: (Object e) {
        if (!endedA.isCompleted) endedA.complete(e);
      },
      onDone: () {
        if (!endedA.isCompleted) endedA.complete(null);
      },
    );
    await Future<void>.delayed(Duration.zero);
    while (chunksA.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // 闸门未放行第一块已到达 = 真流式非整包缓冲。
    expect(chunksA.join(), contains('一'));
    callA.abort();
    callA.abort(); // 幂等
    final endA = await endedA.future.timeout(const Duration(seconds: 5));
    expect(endA, isA<HttpException>(), reason: '仅 abort 必须收尾输出流');
    gates[0].complete();
    final serverEndA = await serverDisconnect[0].timeout(
      const Duration(seconds: 5),
    );
    expect(serverEndA, isNotNull, reason: '服务端必须观察到 abort 断连');
    expect(chunksA.join(), isNot(contains('二')));

    // 场景 B：只取消订阅，不调 abort。同样必须真断。
    final callB = start();
    final responseB = await callB.response;
    final chunksB = <String>[];
    final subB = responseB.body.listen(
      (chunk) => chunksB.add(utf8.decode(chunk)),
      onError: (_) {},
    );
    while (chunksB.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(chunksB.join(), contains('一'));
    await subB.cancel();
    gates[1].complete();
    final serverEndB = await serverDisconnect[1].timeout(
      const Duration(seconds: 5),
    );
    expect(serverEndB, isNotNull, reason: '服务端必须观察到取消订阅断连');
    expect(chunksB.join(), isNot(contains('二')));
  });
}
