import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/assistant/controller.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';
import 'package:linverse_app/platform/local_storage.dart';

import 'fake_assistant.dart';

void main() {
  late FakeAssistant fake;
  late AssistantController chat;

  setUp(() {
    fake = FakeAssistant();
    chat = AssistantController(fake, storage: InMemoryLocalStorage());
    addTearDown(fake.dispose);
    addTearDown(chat.dispose);
  });

  test('三开关读存储初值并写回原站键', () {
    final storage = InMemoryLocalStorage({
      'linverse.deepThink': '1',
      'linverse.useKb': '0',
    });
    final restored = AssistantController(fake, storage: storage);
    addTearDown(restored.dispose);
    expect(restored.deepThinking, isTrue);
    expect(restored.webSearch, isFalse);
    expect(restored.useKb, isFalse);
    restored.deepThinking = false;
    restored.webSearch = true;
    restored.useKb = true;
    expect(storage.read('linverse.deepThink'), '0');
    expect(storage.read('linverse.webSearch'), '1');
    expect(storage.read('linverse.useKb'), '1');
  });

  test('默认仓库不返回伪历史、成功操作或回答', () async {
    const repo = UnavailableAssistantRepository();
    for (final action in <Future<void> Function()>[
      repo.myModels,
      repo.conversations,
      repo.favorites,
      repo.createConversation,
      () => repo.messages('one'),
      () => repo.setStarred('one', true),
      () => repo.deleteConversations({'one'}),
      () => repo.deleteFavorites({'two'}),
      () => repo.favorite('one', 'two'),
      () => repo.saveMistake('one', 'two'),
    ]) {
      await expectLater(action(), throwsA(AssistantFailure.unavailable));
    }
    final event = await repo
        .ask(
          AssistantRequest(question: '问题', model: builtInModels.options.first),
        )
        .single;
    expect((event as AssistantError).failure, AssistantFailure.unavailable);
  });

  test('拒绝空问题、并发发送；断流保留部分，普通异常撤回问题', () async {
    chat.send(' \n');
    expect(fake.requests, isEmpty);
    chat.send('问题');
    chat.send('重复发送');
    expect(fake.requests, hasLength(1));
    fake.streams.last.add(const AssistantToken('部分结果'));
    await fake.streams.last.close();
    expect(chat.turns.single.state, ReplyState.failed);
    expect(chat.turns.single.message, isNull);
    expect(chat.turns.single.answer, '部分结果');
    chat.retry(chat.turns.single);
    fake.streams.last.addError(StateError('private'));
    expect(chat.streaming, isFalse);
    expect(chat.turns, isEmpty);
    fake.reject = true;
    chat.send('问题');
    expect(chat.turns, isEmpty);
    fake.reject = false;
    chat.send('问题');
    fake.streams.last.add(
      const AssistantDone(conversationId: 'one', messageId: 'answer'),
    );
    expect(chat.turns.single.state, ReplyState.complete);
    expect(chat.turns.single.answer, '刚才没收到回答，点重试');
  });

  test('历史先去常驻提示再取最近八条，不含本轮', () {
    for (var index = 1; index <= 5; index++) {
      chat.send('问$index');
      fake.streams.last.add(
        AssistantDone(
          conversationId: 'one',
          messageId: '$index',
          text: '答$index',
        ),
      );
    }
    chat.send('问6');
    fake.streams.last.add(const AssistantToken('作废'));
    fake.streams.last.add(
      const AssistantError(AssistantFailure.failed, message: '本次回答生成异常，请重试'),
    );
    expect(chat.turns.last.answer, isEmpty);
    expect(chat.turns.last.error, '本次回答生成异常，请重试');
    chat.send('问7');
    final history = fake.requests.last.historyMsgs;
    expect(history.map((row) => row['content']), [
      '答2',
      '问3',
      '答3',
      '问4',
      '答4',
      '问5',
      '答5',
      '问6',
    ]);
    expect(history.first['role'], 'assistant');
    expect(history.last['role'], 'user');
  });

  test('reset 清掉旧半截，新词续上', () {
    chat.send('问题');
    fake.streams.single.add(const AssistantToken('旧半截'));
    expect(chat.turns.single.answer, '旧半截');
    fake.streams.single.add(const AssistantReset());
    expect(chat.turns.single.answer, '');
    fake.streams.single.add(const AssistantToken('新答'));
    expect(chat.turns.single.answer, '新答');
  });

  test('done 确认正文和会话，后续请求沿用会话，拒绝错会话结果', () {
    chat.send('第一问');
    fake.streams.single.add(const AssistantToken('暂时'));
    fake.streams.single.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'first',
        text: '最终正文',
      ),
    );
    fake.streams.single.add(const AssistantToken('迟到'));
    expect(chat.turns.single.answer, '最终正文');
    expect(chat.turns.single.state, ReplyState.complete);
    chat.send('追问');
    expect(fake.requests.last.conversationId, 'one');
    fake.streams.last.add(
      const AssistantDone(
        conversationId: 'other',
        messageId: 'second',
        text: '不属于当前会话',
      ),
    );
    expect(chat.turns.single.answer, '最终正文');
    expect(chat.conversationId, 'one');
  });

  test('streamStatus 初始与 status 覆盖，done 标注落消息', () {
    chat.deepThinking = true;
    chat.send('问题');
    expect(chat.turns.single.streamStatus, '正在思考…');
    fake.streams.single.add(const AssistantStatus('正在查课本…'));
    expect(chat.turns.single.streamStatus, '正在查课本…');
    fake.streams.single.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'answer',
        text: '正文',
        thinkSeconds: 8,
        kbUsed: true,
      ),
    );
    final message = chat.turns.single.message!;
    expect(message.thinkSeconds, 8);
    expect(message.deepThink, isTrue);
    expect(message.thinkText, '已查课本 · 已深度思考 · 8 秒');
  });

  test('删除当前会话期间禁止发送、切换和重复删除，成功后解锁', () async {
    await chat.open(const ConversationSummary('one', '历史'));
    final gate = Completer<void>();
    fake.deletionDelay = gate.future;
    final pending = chat.delete({'one'}, favorites: false);
    expect(chat.switching, isTrue);
    chat.send('并发发送');
    await chat.open(null);
    await chat.delete({'other'}, favorites: true);
    expect(fake.requests, isEmpty);
    expect(fake.sessions, isEmpty);
    expect(fake.removedFavorites, isEmpty);
    expect(chat.conversationId, 'one');
    expect(chat.turns.single.message, history);
    gate.complete();
    await pending;
    expect(chat.switching, isFalse);
    expect(chat.conversationId, isNull);
    expect(chat.turns, isEmpty);
    chat.send('新问题');
    expect(fake.requests.single.conversationId, isNull);
  });

  test('删除期间禁止重试，删除失败后保留原会话并允许重试', () async {
    await chat.open(null);
    chat.send('原问题');
    chat.stop();
    final turn = chat.turns.single;
    final gate = Completer<void>();
    fake.deletionDelay = gate.future;
    final pending = chat.delete({'new'}, favorites: false);
    chat.retry(turn);
    expect(fake.requests, hasLength(1));
    expect(chat.turns.single, same(turn));
    gate.completeError(StateError('删除失败'));
    await expectLater(pending, throwsStateError);
    expect(chat.switching, isFalse);
    expect(chat.conversationId, 'new');
    chat.retry(turn);
    expect(fake.requests, hasLength(2));
    expect(fake.requests.last, same(turn.request));
  });

  test('取消订阅异步失败不抛出未捕获异常，也不影响新回答', () async {
    final gate = Completer<void>();
    fake.cancellationDelay = gate.future;
    chat.send('原问题');
    chat.stop();
    fake.cancellationDelay = null;
    chat.send('新问题');
    gate.completeError(StateError('取消失败'));
    await Future<void>.delayed(Duration.zero);
    fake.streams.last.add(const AssistantToken('新回答'));
    expect(chat.turns.first.state, ReplyState.stopped);
    expect(chat.turns.last.answer, '新回答');
    expect(chat.streaming, isTrue);
  });

  test('切换失败保留旧问题；切换成功取消订阅并忽略迟到结果', () async {
    chat.send('原问题');
    fake.reject = true;
    await expectLater(chat.open(null), throwsStateError);
    expect(chat.turns.single.question, '原问题');
    fake.reject = false;
    await chat.open(const ConversationSummary('one', '之前的会话'));
    expect(fake.cancellations, 1);
    fake.streams.single.add(const AssistantToken('过期内容'));
    expect(chat.turns.single.message, history);
    await chat.delete({'one'}, favorites: false);
    expect(chat.turns, isEmpty);
  });
}
