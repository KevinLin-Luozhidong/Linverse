import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/assistant/controller.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';

import 'fake_assistant.dart';

void main() {
  late FakeAssistant fake;
  late AssistantController chat;

  setUp(() {
    fake = FakeAssistant();
    chat = AssistantController(fake);
    addTearDown(fake.dispose);
    addTearDown(chat.dispose);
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

  test('拒绝空问题、并发发送；无 done 断流、流异常、同步异常均可重试', () async {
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
    expect(chat.turns.single.error, AssistantFailure.failed.message);
    fake.reject = true;
    chat.retry(chat.turns.single);
    expect(chat.turns.single.state, ReplyState.failed);
    expect(chat.turns.single.question, '问题');
    fake.reject = false;
    chat.retry(chat.turns.single);
    fake.streams.last.add(
      const AssistantDone(conversationId: 'one', messageId: 'answer'),
    );
    expect(chat.turns.single.state, ReplyState.failed);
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
    expect(chat.turns.last.state, ReplyState.failed);
    expect(chat.conversationId, 'one');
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
