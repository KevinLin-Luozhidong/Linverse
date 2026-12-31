import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/assistant/answer_card.dart';
import 'package:linverse_app/assistant/controller.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/platform/platform_adapter.dart';

import 'fake_assistant.dart';

// P1 线B 对照原站：流式 think（Assistant.tsx:998/1451/1466-1470、
// thinkLabel 471-475）、相关知识点行（158-170/354、styles.css
// .ans-know）、caret 闪烁（styles.css:502-503 blink .9s steps(2)）。
void main() {
  test('splitKnowledge 照原站拆行：顿号/逗号切分，空行不拆', () {
    final split = splitKnowledge('正文第一段\n相关知识点：集合、子集，真包含\n结尾');
    expect(split.body, '正文第一段\n结尾');
    expect(split.know, ['集合', '子集', '真包含']);
    // 冒号后为空不拆、留在正文（原站 m[1] 为空不进 know）。
    final empty = splitKnowledge('相关知识点：\n正文');
    expect(empty.know, isEmpty);
    expect(empty.body, '相关知识点：\n正文');
    // 半角冒号与逗号同样认。
    expect(splitKnowledge('相关知识点: 甲,乙').know, ['甲', '乙']);
  });

  test('thinkText 照原站四项拼接与耗时文案', () {
    AssistantMessage msg({
      num thinkSeconds = 0,
      bool deepThink = false,
      bool webSearched = false,
      bool kbUsed = false,
      bool fallback = false,
    }) => AssistantMessage(
      id: 'm',
      question: 'q',
      answer: 'a',
      modelName: '',
      thinkSeconds: thinkSeconds,
      deepThink: deepThink,
      webSearched: webSearched,
      kbUsed: kbUsed,
      fallback: fallback,
    );
    expect(msg().thinkText, '');
    expect(msg(thinkSeconds: 3).thinkText, '用时 3 秒');
    expect(msg(thinkSeconds: 12, deepThink: true).thinkText, '已深度思考 · 12 秒');
    // 小数秒原样、整数不带 .0（JS 模板串口径）。
    expect(msg(thinkSeconds: 1.2).thinkText, '用时 1.2 秒');
    expect(
      msg(
        thinkSeconds: 5,
        deepThink: true,
        webSearched: true,
        kbUsed: true,
        fallback: true,
      ).thinkText,
      '已联网搜索 · 已查课本 · 备用模型回答 · 已深度思考 · 5 秒',
    );
  });

  testWidgets('流式 streamStatus 显示、caret .9s 闪烁、done 后标注与知识点行', (tester) async {
    final fake = FakeAssistant();
    final chat = AssistantController(fake)..deepThinking = true;
    addTearDown(fake.dispose);
    addTearDown(chat.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AnimatedBuilder(
            animation: chat,
            builder: (context, _) => chat.turns.isEmpty
                ? const SizedBox.shrink()
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(18),
                    child: AnswerCard(
                      key: ObjectKey(chat.turns.last),
                      turn: chat.turns.last,
                      chat: chat,
                      platform: const PlaceholderAdapter(),
                    ),
                  ),
          ),
        ),
      ),
    );

    chat.send('集合是什么');
    await tester.pump();
    // 发送即 streamStatus=正在思考…（Assistant.tsx:998），带转圈行。
    expect(find.text('正在思考…'), findsOneWidget);

    // caret：2px 蓝竖线，半周期 450ms 亮/灭（blink .9s steps(2)）。
    Finder caret() => find.byWidgetPredicate(
      (w) => w is Container && w.constraints?.maxWidth == 2,
    );
    double caretOpacity() => tester
        .widget<Opacity>(
          find.ancestor(of: caret(), matching: find.byType(Opacity)).first,
        )
        .opacity;
    expect(caret(), findsOneWidget);
    expect(caretOpacity(), 1);
    await tester.pump(const Duration(milliseconds: 450));
    expect(caretOpacity(), 0);
    await tester.pump(const Duration(milliseconds: 450));
    expect(caretOpacity(), 1);

    // SSE status 覆盖 streamStatus。
    fake.streams.last.add(const AssistantStatus('正在查课本…'));
    await tester.pump();
    expect(find.text('正在查课本…'), findsOneWidget);
    expect(find.text('正在思考…'), findsNothing);

    fake.streams.last.add(const AssistantToken('集合是一些对象的全体。\n相关知识点：集合、子集'));
    await tester.pump(const Duration(milliseconds: 120));
    // 知识点拆出正文单独成行，正文不再含该行。
    expect(find.text('相关知识点：'), findsOneWidget);
    expect(find.text('集合、'), findsOneWidget);
    expect(find.text('子集'), findsOneWidget);
    expect(find.textContaining('相关知识点：集合'), findsNothing);

    fake.streams.last.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'answer',
        text: '集合是一些对象的全体。\n相关知识点：集合、子集',
        thinkSeconds: 8,
        webSearched: true,
        kbUsed: true,
      ),
    );
    await tester.pumpAndSettle();
    // done 后 streamStatus 换成完成标注拼接，caret 消失。
    expect(find.text('正在查课本…'), findsNothing);
    expect(find.text('已联网搜索 · 已查课本 · 已深度思考 · 8 秒'), findsOneWidget);
    expect(caret(), findsNothing);
    expect(find.text('相关知识点：'), findsOneWidget);
  });
}
