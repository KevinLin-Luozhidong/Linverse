import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/assistant/answer_card.dart';
import 'package:linverse_app/assistant/library_pane.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';
import 'package:linverse_app/pdf/pdf_page.dart';
import 'package:linverse_app/pdf/pdf_source.dart';
import 'package:linverse_app/platform/local_storage.dart';
import 'package:linverse_app/platform/native_text_field.dart';
import 'package:linverse_app/platform/platform_adapter.dart';

import 'fake_assistant.dart';

const done = AssistantDone(conversationId: 'one', messageId: 'answer');

extension on WidgetTester {
  Future<void> start({
    AssistantRepository repository = const UnavailableAssistantRepository(),
    PlatformAdapter platform = const PlaceholderAdapter(),
    double width = 390,
    bool dark = false,
  }) async {
    view.devicePixelRatio = 1;
    view.physicalSize = Size(width, 800);
    addTearDown(view.resetDevicePixelRatio);
    addTearDown(view.resetPhysicalSize);
    if (dark) {
      platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(platformDispatcher.clearPlatformBrightnessTestValue);
    }
    await pumpWidget(
      LinverseApp(assistantRepository: repository, platform: platform),
    );
    await pumpAndSettle();
  }

  Future<void> tapTarget(Finder finder) async {
    await ensureVisible(finder);
    await pumpAndSettle();
    await tap(finder);
    await pumpAndSettle();
  }

  Future<void> label(String text) => tapTarget(find.text(text));
  Future<void> icon(String tooltip) => tapTarget(find.byTooltip(tooltip));
  Future<void> inPane(String text) => tapTarget(
    find.descendant(of: find.byType(LibraryPane), matching: find.text(text)),
  );

  Future<void> ask(String question) async {
    await enterText(find.byType(TextField), question);
    await icon('发送');
  }
}

void main() {
  late FakeAssistant fake;
  setUp(() {
    fake = FakeAssistant();
    addTearDown(fake.dispose);
    // 三开关现读本机存储，隔离上一轮/其他测试文件写下的状态。
    final storage = createLocalStorage();
    storage.write('linverse.deepThink', '0');
    storage.write('linverse.webSearch', '0');
    storage.write('linverse.useKb', '1');
  });

  testWidgets('默认空态与建议直接发送，未接入不假成功', (tester) async {
    await tester.start();
    expect(find.text('随时问问题'), findsNWidgets(2));
    expect(find.text('当前用 GPT 回答，不用填 Key'), findsOneWidget);
    expect(find.text('打字问或拍照问，我会按考试的规矩一步步讲'), findsOneWidget);
    expect(find.text('集合的定义是什么'), findsOneWidget);
    expect(find.text('牛顿第一定律是什么'), findsOneWidget);
    expect(find.text('《阿房宫赋》讲了什么'), findsOneWidget);
    IconButton button(String tooltip) => tester.widget<IconButton>(
      find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == tooltip,
      ),
    );
    expect(button('拍照或选图').onPressed, isNotNull);
    await tester.icon('拍照或选图');
    expect(find.text('当前平台尚未接入拍照或选图。'), findsOneWidget);
    expect(button('符号键盘').onPressed, isNotNull);
    await tester.label('demand 的音标');
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, isEmpty);
    expect(field.maxLines, greaterThan(1));
    expect(find.text('demand 的音标是什么'), findsNothing);
    expect(find.text(AssistantFailure.unavailable.message), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(find.text('收藏'), findsNothing);
    await tester.icon('打开会话栏');
    // 抽屉加载失败照原站静默空态，无重新读取/转圈；无会话不显示管理，
    // 没进过收藏 tab 不显示收藏计数。
    expect(find.text('重新读取'), findsNothing);
    expect(find.text('还没有会话，开始第一次提问吧'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(LibraryPane), matching: find.text('管理')),
      findsNothing,
    );
    expect(find.text('我的收藏'), findsOneWidget);
    await tester.inPane('＋ 新会话');
    expect(find.byType(LibraryPane), findsNothing);
    expect(find.text('demand 的音标是什么'), findsNothing);
  });

  testWidgets('暗色模型菜单内置在前，切换模型和功能后按选择发送', (tester) async {
    await tester.start(repository: fake, dark: true);
    await tester.label('学习工具');
    await tester.label('AI助手');
    await tester.label('GPT');
    expect(find.text('不用填 Key · 默认'), findsOneWidget);
    final positions = [
      '内置',
      '智谱',
      '我的模型',
      '自选模型',
      '功能',
      '深度思考',
      '联网搜索',
    ].map((name) => tester.getTopLeft(find.text(name)).dy).toList();
    expect(positions, orderedEquals(positions.toList()..sort()));
    await tester.label('智谱');
    expect(find.text('GPT'), findsNothing);
    expect(find.text('当前用内置智谱回答，不用填 Key'), findsOneWidget);
    await tester.label('智谱');
    await tester.label('深度思考');
    await tester.label('联网搜索');
    expect(find.byIcon(Icons.check), findsWidgets);
    await tester.label('自选模型');
    expect(find.text('自选模型'), findsOneWidget);
    expect(find.textContaining('不用填 Key'), findsNothing);
    await tester.ask('第一行\n第二行');
    expect(fake.requests.single.model.id, 'mine');
    expect(fake.requests.single.question, '第一行\n第二行');
    expect(fake.requests.single.deepThinking, isTrue);
    expect(fake.requests.single.webSearch, isTrue);
    await tester.label('个人中心');
    expect(fake.cancellations, 0); // 切 tab 常驻显隐，不取消流式
  });

  testWidgets('提问框拦截空回车，Shift+Enter 不发，普通回车只提交一次', (tester) async {
    await tester.start(repository: fake);
    final field = find.byType(TextField);
    NativeTextInput question() =>
        tester.widget<NativeTextInput>(find.byType(NativeTextInput));
    expect(question().group, 'assistant');
    expect(question().fieldKey, 'question');
    expect(question().keepFocus, isTrue);
    expect(question().submitOnEnter, isTrue);
    expect(question().maxLines, 4);
    expect(question().textInputAction, TextInputAction.newline);

    await tester.enterText(field, '  ');
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.enter), isTrue);
    question().onSubmitted!('  ');
    expect(question().controller.text, '  ');
    expect(fake.requests, isEmpty);
    await tester.enterText(field, ' 提问 ');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(fake.requests, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(fake.requests.single.question, '提问');
    expect(question().readOnly, isTrue);
    expect(question().opacity, .6);
    expect(question().controller.text, isEmpty);
    expect(tester.widget<TextField>(field).focusNode!.hasFocus, isFalse);
    fake.streams.single.add(done);
    await tester.pumpAndSettle();
    expect(question().readOnly, isFalse);
    expect(question().opacity, 1);
    await tester.enterText(field, '提交');
    question().onSubmitted!('提交');
    await tester.pumpAndSettle();
    expect(fake.requests.last.question, '提交');
  });

  testWidgets('390 宽多行输入避开键盘，流式长文切到宽屏保持订阅', (tester) async {
    await tester.start(repository: fake);
    tester.view.physicalSize = const Size(390, 720);
    tester.view.viewInsets = const FakeViewPadding(bottom: 330);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    final question = '请帮我理解这一题\n' * 6;
    await tester.enterText(find.byType(TextField), question);
    await tester.pumpAndSettle();
    expect(tester.getBottomRight(find.byTooltip('发送')).dy, lessThan(390));
    await tester.icon('发送');
    expect(fake.requests.single.question, question.trim());
    tester.view.resetViewInsets();
    final answer = '一段连续的长回答' * 80;
    fake.streams.single.add(AssistantToken(answer));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(find.text(answer), findsOneWidget);
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(find.byType(LibraryPane), findsOneWidget);
    expect(fake.cancellations, 0);
    fake.streams.single.add(done);
    await tester.pumpAndSettle();
    expect(find.text(answer), findsOneWidget);
    expect(find.byTooltip('发送'), findsOneWidget);
  });

  testWidgets('配置错误常驻并回填，不覆盖新输入；普通失败撤回并提示原文', (tester) async {
    await tester.start(repository: fake);
    await tester.ask('原问题');
    fake.streams.last.add(
      const AssistantError(AssistantFailure.failed, message: '未配置自定义接口'),
    );
    await tester.pumpAndSettle();
    expect(find.text('自定义接口地址没填对：去设置 → AI 接口，把接口地址填好再提问'), findsOneWidget);
    String input() =>
        tester.widget<TextField>(find.byType(TextField)).controller!.text;
    expect(input(), '原问题');
    await tester.ask('新问题');
    tester.widget<TextField>(find.byType(TextField)).controller!.text = '草稿';
    fake.streams.last.add(
      const AssistantError(AssistantFailure.failed, message: '还没填 AI Key'),
    );
    await tester.pumpAndSettle();
    expect(input(), '草稿');
    expect(find.text('还没填 AI Key'), findsOneWidget);
    await tester.ask('撤回');
    fake.streams.last.add(
      const AssistantError(AssistantFailure.failed, message: '请求失败原文'),
    );
    await tester.pumpAndSettle();
    expect(find.text('撤回'), findsNothing);
    expect(find.text('请求失败原文'), findsOneWidget);
  });

  testWidgets('流式刷新不重建历史正文，done 立即收尾并显示 notice', (tester) async {
    await tester.start(repository: fake);
    await tester.ask('第一题');
    fake.streams.last.add(
      const AssistantDone(conversationId: 'one', messageId: '1', text: '历史正文'),
    );
    await tester.pumpAndSettle();
    await tester.ask('第二题');
    final previous = tester.widget(find.text('历史正文'));
    for (var index = 0; index < 50; index++) {
      fake.streams.last.add(const AssistantToken('词'));
    }
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.widget(find.text('历史正文')), same(previous));
    expect(find.text('词' * 50), findsOneWidget);
    fake.streams.last.add(const AssistantToken('末尾'));
    fake.streams.last.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: '2',
        notice: 'GPT 暂时用不了，这题用智谱回答',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('${'词' * 50}末尾'), findsOneWidget);
    expect(find.text('GPT 暂时用不了，这题用智谱回答'), findsOneWidget);
  });

  testWidgets('流式增量、直接回答跳过、失败无重试与最终回答', (tester) async {
    await tester.start(repository: fake);
    await tester.ask('原问题');
    // 流式状态行照原站 streamStatus，发送即「正在思考…」。
    expect(find.text('正在思考…'), findsOneWidget);
    fake.streams.single.add(const AssistantToken('甲'));
    await tester.pump(const Duration(milliseconds: 119));
    expect(find.text('甲'), findsNothing);
    fake.streams.single.add(const AssistantToken('乙'));
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('甲乙'), findsOneWidget);
    // 原站流式中没有直接回答；它只在整段回落打字机中出现。
    expect(find.text('直接回答'), findsNothing);
    fake.streams.single.add(const AssistantError(AssistantFailure.interrupted));
    await tester.pumpAndSettle();
    expect(find.text('原问题'), findsOneWidget);
    expect(find.text('回答中断了，只收到一部分，再问一次试试'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(find.text('存入错题本'), findsNothing);
    await tester.ask('原问题');
    fake.streams.last.add(const AssistantToken('新回答'));
    fake.streams.last.add(done);
    await tester.pumpAndSettle();
    expect(find.text('原问题'), findsNWidgets(2));
    expect(find.text('新回答'), findsOneWidget);
    expect(find.text('直接回答'), findsNothing);
  });
  testWidgets('窄屏符号键盘八组切组、模板插入、退格及开合', (tester) async {
    await tester.start(width: 320);
    final field = find.byType(TextField);
    final input = tester.widget<TextField>(field).controller!;
    await tester.enterText(field, 'ab');
    input.selection = const TextSelection.collapsed(offset: 1);
    await tester.icon('符号键盘');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    // 原站 8 组：√ 在「分数根号」组，插入 \\sqrt{} 且光标落 {} 内。
    await tester.label('分数根号');
    await tester.label('√');
    expect(input.text, r'a\sqrt{}b');
    expect(input.selection.baseOffset, 7);
    await tester.label('希腊');
    await tester.label('α');
    expect(input.text, r'a\sqrt{α}b');
    await tester.tapTarget(find.bySemanticsLabel('退格'));
    expect(input.text, r'a\sqrt{}b');
    expect(find.text('清空'), findsNothing);
    await tester.tapTarget(find.bySemanticsLabel('收起符号盘'));
    expect(find.text('希腊'), findsNothing);
    await tester.icon('符号键盘');
    expect(find.text('数字'), findsOneWidget);
    await tester.icon('符号键盘');
    expect(find.text('数字'), findsNothing);
  });

  testWidgets('点击引用：无 PDF 就地展开详情，有 PDF 按书页偏移打开并可关闭', (tester) async {
    await tester.start(repository: fake);
    await tester.ask('查原文');
    fake.streams.single.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'answer',
        text: '回答',
        citations: [
          VerifiedCitation(book: '物理', page: 3, excerpt: '第二章 · 牛顿定律 · 第 3 页'),
          VerifiedCitation(
            book: '数学',
            page: 52,
            excerpt: '第一章 · 集合 · 第 52 页',
            pdf: PdfBook(offset: 9),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('参考课本'), findsOneWidget);
    expect(find.text('已核验'), findsNothing);
    expect(find.text('暂无 PDF'), findsOneWidget);
    await tester.label('物理');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('引用详情'), findsOneWidget);
    expect(find.text('该书暂无原书 PDF'), findsOneWidget);
    expect(find.text('书名：物理'), findsOneWidget);
    expect(find.text('章节：第二章'), findsOneWidget);
    expect(find.text('节：牛顿定律'), findsOneWidget);
    expect(find.text('页码：第3页'), findsOneWidget);
    expect(find.byType(PdfPage), findsNothing);
    await tester.label('关闭');
    await tester.label('数学');
    expect(tester.widget<PdfPage>(find.byType(PdfPage)).initialPage, 61);
    expect(find.text('课本打不开：加载失败'), findsOneWidget);
    await tester.tapTarget(find.bySemanticsLabel('关闭'));
    expect(find.text('数学'), findsOneWidget);
  });
  testWidgets('原样保留正文，参考课本、折叠候选、联网来源分区', (tester) async {
    await tester.start(repository: fake, dark: true);
    await tester.ask('公式');
    const raw =
        r'**原文** $x^2$ \frac{1}{2}'
        '\n下一行  ';
    fake.streams.single.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'answer',
        text: raw,
        citationStatus: 'unverified',
        candidates: [
          KbCitation(book: '物理必修一', chapter: '第二章', section: '牛顿定律', page: 3),
        ],
        sources: [(title: '资料站', url: 'https://example.invalid/lesson')],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(raw), findsOneWidget);
    expect(find.text('参考课本'), findsNothing);
    expect(find.text('物理必修一'), findsNothing);
    expect(find.text('信息来源'), findsOneWidget);
    expect(find.text('https://example.invalid/lesson'), findsOneWidget);
    await tester.label('检索候选材料（未确认引用）');
    expect(find.text('物理必修一'), findsOneWidget);
    expect(find.text('第二章 · 牛顿定律 · 第3页'), findsOneWidget);
    await tester.label('复制');
    expect(find.text('复制失败'), findsOneWidget);
    await tester.label('分享');
    expect(find.text('分享失败'), findsOneWidget);
  });
  for (final shareAvailable in [true, false]) {
    testWidgets('正文长按复制、分享${shareAvailable ? '选区' : '失败退回复制'}，不拦截卡片和输入', (
      tester,
    ) async {
      final platform = FakePlatform();
      final writes = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          writes.add(call.arguments['text']);
        }
        if (call.method == 'Clipboard.hasStrings') return {'value': false};
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.start(
        repository: fake,
        platform: shareAvailable ? platform : const PlaceholderAdapter(),
      );
      await tester.label('集合的定义是什么');
      expect(fake.requests.single.question, '集合的定义是什么');
      const answer = 'alpha beta';
      fake.streams.single.add(
        const AssistantDone(
          conversationId: 'one',
          messageId: 'answer',
          text: answer,
        ),
      );
      await tester.pumpAndSettle();
      final toolbar = find.byType(AdaptiveTextSelectionToolbar);
      Finder action(String title) =>
          find.descendant(of: toolbar, matching: find.text(title));
      Future<void> selectWord() async {
        await tester.longPressAt(
          tester.getTopLeft(find.text(answer)) + const Offset(22, 14),
        );
        await tester.pumpAndSettle();
        expect(action('复制'), findsOneWidget);
        expect(action('全选'), findsOneWidget);
        expect(action('分享'), findsOneWidget);
        expect(
          tester.widget<Text>(action('分享')).style?.fontFamily,
          'NotoSansSC',
        );
      }

      await selectWord();
      await tester.tap(action('复制'));
      await tester.pumpAndSettle();
      expect(writes, ['alpha']);
      expect(toolbar, findsNothing);
      await selectWord();
      await tester.tap(action('分享'));
      await tester.pumpAndSettle();
      expect(toolbar, findsNothing);
      expect(platform.shared, shareAvailable ? 'alpha' : null);
      expect(writes, ['alpha', if (!shareAvailable) 'alpha']);
      await tester.enterText(find.byType(TextField), '新问题');
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '新问题',
      );
      if (shareAvailable) {
        await tester.label('复制');
        expect(platform.copied, answer);
      }
    });
  }

  testWidgets('操作经平台与仓库，失败不假报，科目选择与收藏 toggle', (tester) async {
    final platform = FakePlatform();
    await tester.start(repository: fake, platform: platform);
    await tester.ask('原题');
    fake.streams.single.add(const AssistantToken('原回答'));
    await tester.pump();
    expect(find.text('直接回答'), findsNothing);
    fake.streams.single.add(done);
    await tester.pumpAndSettle();
    expect(find.text('直接回答'), findsNothing);
    await tester.label('复制');
    expect(find.text('已复制'), findsOneWidget);
    await tester.label('分享');
    expect(platform.copied, '原回答');
    expect(platform.shared, '原回答');
    fake.reject = true;
    await tester.label('收藏');
    expect(find.text('收藏失败'), findsOneWidget);
    expect(fake.saved, isNull);
    fake.reject = false;
    await tester.label('收藏');
    expect(find.text('已收藏'), findsWidgets);
    // 未选科目不存入错题本，toast 请先选择科目。
    await tester.label('存入错题本');
    expect(find.text('请先选择科目'), findsOneWidget);
    expect(fake.mistake, isNull);
    await tester.label('请选择科目');
    await tester.tap(find.text('数学').last);
    await tester.pumpAndSettle();
    await tester.label('存入错题本');
    expect(fake.saved, ('one', 'answer'));
    expect(fake.mistake, ('one', 'answer'));
    expect(find.text('已存入错题本'), findsOneWidget);
    await tester.tap(find.text('已收藏').first);
    await tester.pumpAndSettle();
    expect(find.text('已取消收藏'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
  });
  testWidgets('流式完成刷新会话列表时保留管理模式和批量选择', (tester) async {
    fake.sessions.addAll(const [
      ConversationSummary('two', '力学'),
      ConversationSummary('three', '英语'),
    ]);
    await tester.start(repository: fake, width: 1024);
    await tester.ask('新问题');
    await tester.inPane('管理');
    await tester.inPane('力学');
    await tester.inPane('英语');
    fake.sessions.insert(0, const ConversationSummary('one', '新会话'));
    fake.streams.single.add(const AssistantToken('回答'));
    fake.streams.single.add(done);
    await tester.pumpAndSettle();
    expect(find.text('新会话'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.text('已选 2 个'), findsOneWidget);
    await tester.inPane('删除所选');
    expect(fake.deletions, isEmpty);
    await tester.inPane('确认删除 2 个');
    expect(fake.deletions.single, {'two', 'three'});
  });

  testWidgets('新建会话失败不插入幽灵会话并提示', (tester) async {
    fake.sessions.add(const ConversationSummary('one', '历史会话'));
    await tester.start(repository: fake, width: 1024);
    await tester.ask('先发一问');
    fake.reject = true;
    await tester.inPane('＋ 新会话');
    expect(find.text('新会话创建失败，请重试'), findsOneWidget);
    expect(fake.sessions, [const ConversationSummary('one', '历史会话')]);
    expect(find.text('历史会话'), findsOneWidget);
  });

  testWidgets('删除会话失败保留列表和当前会话并提示', (tester) async {
    fake.sessions.add(const ConversationSummary('one', '历史会话'));
    await tester.start(repository: fake, width: 1024);
    await tester.inPane('历史会话');
    await tester.tapTarget(find.byTooltip('删除会话').first);
    fake.reject = true;
    await tester.inPane('确认删除');
    expect(find.text('删除失败'), findsOneWidget);
    expect(fake.sessions, [const ConversationSummary('one', '历史会话')]);
    expect(find.text('历史会话'), findsOneWidget);
    await tester.inPane('历史会话');
    expect(find.text('历史问题'), findsOneWidget);
  });

  testWidgets('抽屉新建、选择、星标、单删取消与确认、批量删除会话', (tester) async {
    fake.sessions.addAll(const [
      ConversationSummary('one', '力学'),
      ConversationSummary('two', '英语'),
    ]);
    await tester.start(repository: fake);
    await tester.icon('打开会话栏');
    await tester.tapTarget(find.byTooltip('收藏会话').first);
    expect(fake.sessions.first.starred, isTrue);
    expect(find.byTooltip('取消收藏会话'), findsOneWidget);
    await tester.inPane('力学');
    expect(find.text('历史回答'), findsOneWidget);
    await tester.icon('打开会话栏');
    await tester.inPane('＋ 新会话');
    expect(find.text('随时问问题'), findsNWidgets(2));
    await tester.ask('新的问题');
    expect(fake.requests.single.conversationId, 'new');
    await tester.icon('打开会话栏');
    // 单删两步：垃圾桶原地变红色「确认删除」，再点才真删，无弹窗。
    await tester.tapTarget(find.byTooltip('删除会话').first);
    expect(find.text('确认删除'), findsOneWidget);
    expect(fake.deletions, isEmpty);
    await tester.inPane('确认删除');
    expect(fake.deletions.single, {'new'});
    expect(fake.cancellations, 1); // 删除当前会话取消流式
    await tester.inPane('管理');
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('已选 0 个'), findsOneWidget);
    await tester.inPane('删除所选');
    expect(fake.deletions, hasLength(1));
    await tester.inPane('全选');
    expect(find.text('取消全选'), findsOneWidget);
    expect(find.text('已选 2 个'), findsOneWidget);
    await tester.inPane('取消全选');
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('已选 0 个'), findsOneWidget);
    await tester.inPane('全选');
    await tester.inPane('删除所选');
    expect(find.text('确认删除 2 个'), findsOneWidget);
    expect(fake.deletions, hasLength(1));
    // 勾选变化重置批量确认态，回到「删除所选」。
    await tester.inPane('英语');
    expect(find.text('删除所选'), findsOneWidget);
    expect(find.text('已选 1 个'), findsOneWidget);
    await tester.inPane('英语');
    await tester.inPane('删除所选');
    final deleting = Completer<void>();
    fake.deletionDelay = deleting.future;
    await tester.inPane('确认删除 2 个');
    expect(find.text('删除中…'), findsOneWidget);
    deleting.complete();
    await tester.pumpAndSettle();
    expect(fake.deletions.last, {'one', 'two'});
    expect(find.text('还没有会话，开始第一次提问吧'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(LibraryPane), matching: find.text('管理')),
      findsNothing,
    );
  });

  testWidgets('收藏可查看，删除失败保留，批量删除不删原会话', (tester) async {
    fake.sessions.add(const ConversationSummary('one', '力学'));
    fake.bookmarks.addAll(const [
      AssistantFavorite(
        'first',
        '收藏一',
        conversationId: 'one',
        message: history,
      ),
      AssistantFavorite(
        'second',
        '收藏二',
        conversationId: 'one',
        message: history,
      ),
    ]);
    await tester.start(repository: fake);
    await tester.icon('打开会话栏');
    // 没进过收藏 tab 不带计数（原站 favs 懒加载），进过后才带 · n；
    // 收藏 tab 不显示管理按钮。
    expect(find.text('我的收藏'), findsOneWidget);
    expect(find.text('我的收藏 · 2'), findsNothing);
    await tester.inPane('我的收藏');
    expect(find.text('我的收藏 · 2'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(LibraryPane), matching: find.text('管理')),
      findsNothing,
    );
    // 切回会话 tab 后计数保留（进过收藏 tab）。
    await tester.inPane('会话');
    expect(find.text('我的收藏 · 2'), findsOneWidget);
    expect(find.text('力学'), findsOneWidget);
    await tester.inPane('我的收藏 · 2');
    await tester.inPane('收藏一');
    expect(find.text('历史回答'), findsOneWidget);
    // 取消收藏一点即删、无确认；失败静默保留卡片。
    fake.reject = true;
    await tester.tapTarget(
      find
          .descendant(of: find.byType(LibraryPane), matching: find.text('取消收藏'))
          .first,
    );
    expect(find.text(AssistantFailure.failed.message), findsNothing);
    expect(find.text('收藏一'), findsOneWidget);
    expect(fake.removedFavorites, isEmpty);
    fake.reject = false;
    await tester.tapTarget(
      find
          .descendant(of: find.byType(LibraryPane), matching: find.text('取消收藏'))
          .first,
    );
    expect(find.text('我的收藏 · 1'), findsOneWidget);
    await tester.tapTarget(
      find
          .descendant(of: find.byType(LibraryPane), matching: find.text('取消收藏'))
          .first,
    );
    expect(fake.removedFavorites, [
      {'first'},
      {'second'},
    ]);
    expect(find.text('还没有收藏，在 AI 回答卡片上点收藏试试'), findsOneWidget);
    await tester.inPane('会话');
    expect(find.text('力学'), findsOneWidget);
  });

  testWidgets('桌面会话栏和导航栏并列，收起后保留消息，收藏列表刷新', (tester) async {
    fake.sessions.add(const ConversationSummary('one', '历史会话'));
    await tester.start(repository: fake, width: 1024);
    expect(find.byKey(const ValueKey('app-sidebar')), findsOneWidget);
    expect(find.byType(LibraryPane), findsOneWidget);
    expect(find.byType(Drawer), findsNothing);
    await tester.inPane('历史会话');
    await tester.inPane('我的收藏');
    expect(find.text('还没有收藏，在 AI 回答卡片上点收藏试试'), findsOneWidget);
    await tester.tapTarget(
      find.descendant(of: find.byType(AnswerCard), matching: find.text('收藏')),
    );
    expect(find.text('收藏的回答'), findsOneWidget);
    expect(find.text('我的收藏 · 1'), findsOneWidget);
    await tester.icon('收起会话栏');
    expect(find.byType(LibraryPane), findsNothing);
    expect(find.text('历史问题'), findsOneWidget);
    await tester.icon('打开会话栏');
    expect(find.byType(LibraryPane), findsOneWidget);
  });
}
