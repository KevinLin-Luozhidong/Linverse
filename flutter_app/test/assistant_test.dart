import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/assistant/answer_card.dart';
import 'package:linverse_app/assistant/library_pane.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';
import 'package:linverse_app/pdf/pdf_page.dart';
import 'package:linverse_app/pdf/pdf_source.dart';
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
    expect(find.text('demand 的音标是什么'), findsOneWidget);
    expect(find.text(AssistantFailure.unavailable.message), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('收藏'), findsNothing);
    await tester.icon('打开会话栏');
    expect(find.text('重新读取'), findsOneWidget);
    expect(find.text('还没有会话'), findsNothing);
    await tester.inPane('＋ 新会话');
    expect(find.byType(LibraryPane), findsOneWidget);
    await tester.tapAt(const Offset(380, 400));
    await tester.pumpAndSettle();
    expect(find.text('demand 的音标是什么'), findsOneWidget);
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
    expect(fake.cancellations, 1);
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
    expect(fake.requests.single.question, question);
    tester.view.resetViewInsets();
    final answer = '一段连续的长回答' * 80;
    fake.streams.single.add(AssistantToken(answer));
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

  testWidgets('流式增量、停止、迟到 token、失败重试与最终回答', (tester) async {
    await tester.start(repository: fake);
    await tester.ask('原问题');
    expect(find.text('正在回答…'), findsOneWidget);
    fake.streams.single.add(const AssistantToken('甲'));
    await tester.pump();
    expect(find.text('甲'), findsOneWidget);
    fake.streams.single.add(const AssistantToken('乙'));
    await tester.pump();
    expect(find.text('甲乙'), findsOneWidget);
    await tester.icon('停止');
    expect(fake.cancellations, 1);
    fake.streams.single.add(const AssistantToken('丙'));
    await tester.pump();
    expect(find.text('甲乙'), findsOneWidget);
    expect(find.text('已停止接收回答。'), findsOneWidget);
    expect(find.text('存错题'), findsNothing);
    await tester.label('重试');
    fake.streams.last.add(const AssistantError(AssistantFailure.interrupted));
    await tester.pumpAndSettle();
    expect(find.text('原问题'), findsOneWidget);
    expect(find.text('回答中断了，请重试。'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '下一条草稿');
    await tester.label('重试');
    expect(fake.requests, everyElement(same(fake.requests.first)));
    expect(fake.requests, hasLength(3));
    fake.streams.last.add(const AssistantToken('新回答'));
    fake.streams.last.add(done);
    await tester.pumpAndSettle();
    expect(find.text('原问题'), findsOneWidget);
    expect(find.text('新回答'), findsOneWidget);
    expect(find.text('下一条草稿'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(find.byTooltip('停止'), findsNothing);
  });

  testWidgets('窄屏符号键盘可切组、光标插入、删除、清空及开合', (tester) async {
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
    await tester.label('√');
    expect(input.text, 'a√b');
    await tester.label('希腊');
    await tester.label('α');
    expect(input.text, 'a√αb');
    await tester.icon('删除');
    expect(input.text, 'a√b');
    await tester.icon('关闭符号键盘');
    expect(find.text('希腊'), findsNothing);
    await tester.icon('符号键盘');
    await tester.label('清空');
    expect(input.text, isEmpty);
    await tester.icon('符号键盘');
    expect(find.text('清空'), findsNothing);
  });

  testWidgets('点击已核验引用：无 PDF 显示详情，有 PDF 按书页偏移打开并可关闭', (tester) async {
    await tester.start(repository: fake);
    await tester.ask('查原文');
    fake.streams.single.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'answer',
        text: '回答',
        citations: [
          VerifiedCitation(book: '物理', page: 3, excerpt: '物理原文'),
          VerifiedCitation(
            book: '数学',
            page: 52,
            excerpt: '数学原文',
            pdf: PdfBook(offset: 9),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.label('物理原文');
    expect(find.text('引用详情'), findsOneWidget);
    expect(find.textContaining('物理 · 第 3 页\n\n物理原文'), findsOneWidget);
    expect(find.byType(PdfPage), findsNothing);
    await tester.label('关闭');
    await tester.label('数学原文');
    expect(tester.widget<PdfPage>(find.byType(PdfPage)).initialPage, 61);
    expect(find.text('课本打不开：加载失败'), findsOneWidget);
    await tester.tapTarget(find.bySemanticsLabel('关闭'));
    expect(find.text('数学原文'), findsOneWidget);
  });

  testWidgets('原样保留正文，已核验课本、折叠候选、联网来源分区', (tester) async {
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
        citations: [VerifiedCitation(book: '数学必修一', page: 52, excerpt: '课本原文')],
        candidates: [(title: '相近章节', excerpt: '仅供核验')],
        sources: [(title: '资料站', url: 'https://example.invalid/lesson')],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(raw), findsOneWidget);
    expect(find.text('参考课本'), findsOneWidget);
    expect(find.text('已核验'), findsOneWidget);
    expect(find.text('数学必修一 · 第 52 页'), findsOneWidget);
    expect(find.text('课本原文'), findsOneWidget);
    expect(find.text('仅供核验'), findsNothing);
    expect(find.text('信息来源'), findsOneWidget);
    expect(find.text('https://example.invalid/lesson'), findsOneWidget);
    await tester.label('未确认候选（1）');
    expect(find.text('仅供核验'), findsOneWidget);
    await tester.label('复制');
    expect(find.text('复制功能尚未接入。'), findsOneWidget);
    await tester.label('分享');
    expect(find.text('分享功能尚未接入。'), findsOneWidget);
  });

  testWidgets('操作经平台与仓库，失败不假报，直接回答携带原回答 ID', (tester) async {
    final platform = FakePlatform();
    await tester.start(repository: fake, platform: platform);
    await tester.ask('原题');
    fake.streams.single.add(const AssistantToken('原回答'));
    fake.streams.single.add(done);
    await tester.pumpAndSettle();
    await tester.label('复制');
    await tester.label('分享');
    expect(platform.copied, '原回答');
    expect(platform.shared, '原回答');
    fake.reject = true;
    await tester.label('收藏');
    expect(find.text('收藏没成功，请稍后重试。'), findsOneWidget);
    expect(fake.saved, isNull);
    fake.reject = false;
    await tester.label('收藏');
    await tester.label('存错题');
    expect(fake.saved, ('one', 'answer'));
    expect(fake.mistake, ('one', 'answer'));
    await tester.label('直接回答');
    expect(fake.requests.last.directAnswerTo, 'answer');
    expect(fake.requests.last.question, '原题');
    expect(fake.requests.last.conversationId, 'one');
    await tester.icon('停止');
    expect(fake.cancellations, 2);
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
    await tester.inPane('删除所选（2）');
    await tester.label('确认删除');
    expect(fake.deletions.single, {'two', 'three'});
  });

  testWidgets('抽屉新建、选择、星标、单删取消与确认、批量删除会话', (tester) async {
    fake.sessions.addAll(const [
      ConversationSummary('one', '力学'),
      ConversationSummary('two', '英语'),
    ]);
    await tester.start(repository: fake);
    await tester.icon('打开会话栏');
    await tester.tapTarget(find.byTooltip('星标').first);
    expect(fake.sessions.first.starred, isTrue);
    expect(find.byTooltip('取消星标'), findsOneWidget);
    await tester.inPane('力学');
    expect(find.text('历史回答'), findsOneWidget);
    await tester.icon('打开会话栏');
    await tester.inPane('＋ 新会话');
    expect(find.text('随时问问题'), findsNWidgets(2));
    await tester.ask('新的问题');
    expect(fake.requests.single.conversationId, 'new');
    await tester.icon('打开会话栏');
    await tester.tapTarget(find.byTooltip('删除会话').first);
    await tester.label('取消');
    expect(fake.deletions, isEmpty);
    await tester.tapTarget(find.byTooltip('删除会话').first);
    await tester.label('确认删除');
    expect(fake.deletions.single, {'new'});
    expect(fake.cancellations, 1);
    await tester.inPane('管理');
    await tester.inPane('力学');
    await tester.inPane('英语');
    await tester.inPane('删除所选（2）');
    expect(fake.deletions, hasLength(1));
    await tester.label('确认删除');
    expect(fake.deletions.last, {'one', 'two'});
    expect(find.text('还没有会话，开始第一次提问吧'), findsOneWidget);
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
    await tester.inPane('我的收藏 · 2');
    await tester.inPane('收藏一');
    expect(find.text('历史回答'), findsOneWidget);
    fake.reject = true;
    await tester.tapTarget(find.descendant(of: find.byType(LibraryPane), matching: find.text('取消收藏')).first);
    await tester.label('确认删除');
    expect(find.text(AssistantFailure.failed.message), findsOneWidget);
    expect(fake.removedFavorites, isEmpty);
    fake.reject = false;
    await tester.tapTarget(find.descendant(of: find.byType(LibraryPane), matching: find.text('取消收藏')).first);
    await tester.label('确认删除');
    await tester.tapTarget(find.descendant(of: find.byType(LibraryPane), matching: find.text('取消收藏')).first);
    await tester.label('确认删除');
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
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(LibraryPane), findsOneWidget);
    expect(find.byType(Drawer), findsNothing);
    await tester.inPane('历史会话');
    await tester.inPane('我的收藏');
    expect(find.text('还没有收藏，在 AI 回答卡片上点收藏试试'), findsOneWidget);
    await tester.tapTarget(
      find.descendant(of: find.byType(AnswerCard), matching: find.text('收藏')),
    );
    expect(find.text('收藏的回答'), findsOneWidget);
    await tester.icon('收起会话栏');
    expect(find.byType(LibraryPane), findsNothing);
    expect(find.text('历史问题'), findsOneWidget);
    await tester.icon('打开会话栏');
    expect(find.byType(LibraryPane), findsOneWidget);
  });
}
