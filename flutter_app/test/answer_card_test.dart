import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/assistant/answer_card.dart';
import 'package:linverse_app/assistant/controller.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';
import 'package:linverse_app/formula/formula.dart';
import 'package:linverse_app/pdf/pdf_source.dart';
import 'package:linverse_app/platform/platform_adapter.dart';
import 'package:linverse_app/theme/glass.dart';
import 'package:linverse_app/theme/tokens.dart';

// 回答卡 P0 对照原站 Assistant.tsx AnswerCard：文案/顺序/展开/ toast 逐项核。
class _Repo extends UnavailableAssistantRepository {
  final streams = <StreamController<AssistantEvent>>[];
  final favs = <AssistantFavorite>[];
  final deletedFavs = <Set<String>>[];
  (String, String)? savedFav;
  (String, String, String?)? mistake;
  Completer<void>? mistakeDelay;
  String favQuestion = '';
  String favAnswer = '';

  @override
  Stream<AssistantEvent> ask(AssistantRequest request) {
    final stream = StreamController<AssistantEvent>(sync: true);
    streams.add(stream);
    return stream.stream;
  }

  @override
  Future<List<AssistantFavorite>> favorites() async => List.of(favs);

  @override
  Future<void> favorite(String conversationId, String messageId) async {
    savedFav = (conversationId, messageId);
    favs.insert(
      0,
      AssistantFavorite(
        'fav1',
        favQuestion,
        conversationId: conversationId,
        message: AssistantMessage(
          id: messageId,
          question: favQuestion,
          answer: favAnswer,
          modelName: '',
        ),
      ),
    );
  }

  @override
  Future<void> deleteFavorites(Set<String> ids) async {
    deletedFavs.add(ids);
    favs.removeWhere((fav) => ids.contains(fav.id));
  }

  @override
  Future<void> saveMistake(
    String conversationId,
    String messageId, {
    String? subject,
  }) async {
    await mistakeDelay?.future;
    mistake = (conversationId, messageId, subject);
  }
}

class _Platform extends PlaceholderAdapter {
  String? copied;
  String? shared;
  Uri? opened;
  bool copyFails = false;
  bool shareUnsupported = false;
  Object? shareError;

  @override
  Future<void> copyText(String text) async {
    if (copyFails) throw StateError('no clipboard');
    copied = text;
  }

  @override
  Future<void> shareText(String text) async {
    if (shareError != null) throw shareError!;
    if (shareUnsupported) throw UnsupportedError('no share');
    shared = text;
  }

  @override
  Future<void> openExternal(Uri uri) async => opened = uri;
}

extension on WidgetTester {
  Future<void> tapText(String text) async {
    final finder = find.text(text);
    await ensureVisible(finder);
    await pumpAndSettle();
    await tap(finder);
    await pumpAndSettle();
  }
}

void main() {
  late _Repo repo;
  late _Platform platform;
  late AssistantController chat;

  setUp(() {
    repo = _Repo();
    platform = _Platform();
    chat = AssistantController(repo);
    addTearDown(chat.dispose);
    addTearDown(() {
      for (final stream in repo.streams) {
        stream.close();
      }
    });
  });

  Future<void> pumpCard(WidgetTester tester) async {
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
                      platform: platform,
                    ),
                  ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> complete(
    WidgetTester tester, {
    String question = '原题',
    String answer = '原回答',
    List<VerifiedCitation> citations = const [],
    List<UnverifiedCandidate> candidates = const [],
    List<WebSource> sources = const [],
    String? citationStatus,
    bool typewriter = false,
  }) async {
    repo.favQuestion = question;
    repo.favAnswer = answer;
    chat.send(question);
    await tester.pump();
    repo.streams.last.add(AssistantToken(answer));
    repo.streams.last.add(
      AssistantDone(
        conversationId: 'one',
        messageId: 'answer',
        text: answer,
        citations: citations,
        candidates: candidates,
        sources: sources,
        citationStatus: citationStatus,
        typewriter: typewriter,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('回答正文通栏无玻璃气泡，使用原站字号、行高与墨色，提问保留气泡', (tester) async {
    await pumpCard(tester);
    await complete(tester);
    final body = find.byType(AnswerBody);
    final style = tester.widget<AnswerBody>(body).style!;
    expect(style.height, 1.75);
    expect(style.fontSize, 16);
    expect(style.color, Tokens.light.ink);
    expect(tester.getTopLeft(body).dx, 18);
    expect(tester.getSize(body).width, 390 - 36);
    expect(
      find.ancestor(of: body, matching: find.byType(GlassSurface)),
      findsNothing,
    );
    expect(
      find.ancestor(of: find.text('原题'), matching: find.byType(DecoratedBox)),
      findsWidgets,
    );
  });

  testWidgets('参考课本一个块多行、无模型名/已核验，无PDF详情就地展开', (tester) async {
    await pumpCard(tester);
    await complete(
      tester,
      citations: const [
        VerifiedCitation(book: '物理必修一', page: 3, excerpt: '第二章 · 牛顿定律 · 第 3 页'),
        VerifiedCitation(
          book: '数学必修一',
          page: 0,
          excerpt: '第一章 · 集合',
          pdf: PdfBook(offset: 9),
        ),
      ],
    );
    expect(find.text('参考课本'), findsOneWidget);
    expect(find.text('已核验'), findsNothing);
    expect(find.text('GPT'), findsNothing);
    expect(find.text('物理必修一'), findsOneWidget);
    expect(find.text('第二章 · 牛顿定律 · 第3页'), findsOneWidget);
    expect(find.text('数学必修一'), findsOneWidget);
    expect(find.text('第一章 · 集合 · 前言'), findsOneWidget);
    // 只有无 PDF 的那条带角标。
    expect(find.text('暂无 PDF'), findsOneWidget);
    await tester.tapText('物理必修一');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('引用详情'), findsOneWidget);
    expect(find.text('该书暂无原书 PDF'), findsOneWidget);
    expect(find.text('书名：物理必修一'), findsOneWidget);
    expect(find.text('章节：第二章'), findsOneWidget);
    expect(find.text('节：牛顿定律'), findsOneWidget);
    expect(find.text('页码：第3页'), findsOneWidget);
    await tester.tapText('关闭');
    expect(find.text('引用详情'), findsNothing);
  });

  testWidgets('候选折叠文案与行可点，信息来源行可点开外链', (tester) async {
    await pumpCard(tester);
    await complete(
      tester,
      candidates: const [
        KbCitation(
          book: '化学必修一',
          chapter: '第一章',
          section: '物质的量',
          page: 5,
          pageEnd: 5,
        ),
      ],
      sources: const [(title: '资料站', url: 'https://example.invalid/lesson')],
      citationStatus: 'unverified',
    );
    expect(find.text('检索候选材料（未确认引用）'), findsOneWidget);
    expect(find.text('化学必修一'), findsNothing);
    await tester.tapText('检索候选材料（未确认引用）');
    expect(find.text('化学必修一'), findsOneWidget);
    expect(find.text('第一章 · 物质的量 · 第5页'), findsOneWidget);
    expect(find.text('暂无 PDF'), findsOneWidget);
    await tester.tapText('化学必修一');
    expect(find.text('引用详情'), findsOneWidget);
    expect(find.text('书名：化学必修一'), findsOneWidget);
    await tester.tapText('关闭');
    expect(find.text('信息来源'), findsOneWidget);
    await tester.tapText('https://example.invalid/lesson');
    expect(platform.opened, Uri.parse('https://example.invalid/lesson'));
  });

  testWidgets('操作栏顺序、科目推断/手选、存入忙态与收藏 toggle', (tester) async {
    await pumpCard(tester);
    await complete(
      tester,
      citations: const [
        VerifiedCitation(book: '某参考书', page: 1, excerpt: '第一章 · 第 1 页'),
      ],
    );
    // 顺序：复制 / 分享 / 存入错题本 / 科目select / 收藏（按行内阅读序）。
    final labels = ['复制', '分享', '存入错题本', '请选择科目', '收藏'];
    final centers = [
      for (final label in labels) tester.getCenter(find.text(label)),
    ];
    final sorted = [...centers]
      ..sort((a, b) {
        final dy = (a.dy / 10).round().compareTo((b.dy / 10).round());
        return dy != 0 ? dy : a.dx.compareTo(b.dx);
      });
    expect(centers, orderedEquals(sorted));
    expect(find.byIcon(Icons.favorite_border), findsOneWidget);

    // 未选科目不存、toast 请先选择科目。
    await tester.tapText('存入错题本');
    expect(find.text('请先选择科目'), findsOneWidget);
    expect(repo.mistake, isNull);

    // 科目下拉走统一学科顺序：语文、数学、英语、物理、化学、生物…
    final dropdown = tester.widget<DropdownButton<String>>(
      find.byType(DropdownButton<String>),
    );
    expect(
      dropdown.items!.map((item) => item.value).toList(),
      ['请选择科目', '语文', '数学', '英语', '物理', '化学', '生物', '历史', '地理', '政治'],
    );

    // 手选物理后存入，忙时显示存入中…，完成 toast 已存入错题本。
    await tester.tapText('请选择科目');
    await tester.tap(find.text('物理').last);
    await tester.pumpAndSettle();
    expect(find.text('物理'), findsOneWidget);
    repo.mistakeDelay = Completer<void>();
    await tester.tapText('存入错题本');
    expect(find.text('存入中…'), findsOneWidget);
    repo.mistakeDelay!.complete();
    await tester.pumpAndSettle();
    expect(repo.mistake, ('one', 'answer', '物理'));
    expect(find.text('已存入错题本'), findsOneWidget);

    // 收藏 toggle：已收藏 ↔ 收藏，toast 逐字照原站。
    await tester.tapText('收藏');
    expect(find.text('已收藏'), findsWidgets);
    expect(repo.savedFav, ('one', 'answer'));
    await tester.tap(find.text('已收藏').first);
    await tester.pumpAndSettle();
    expect(find.text('已取消收藏'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(repo.deletedFavs, [
      {'fav1'},
    ]);
  });

  testWidgets('引用书名只认出一种科目时 select 默认该科目', (tester) async {
    await pumpCard(tester);
    await complete(
      tester,
      citations: const [
        VerifiedCitation(book: '数学必修一', page: 52, excerpt: '第一章 · 第 52 页'),
      ],
    );
    expect(find.text('数学'), findsOneWidget);
    expect(find.text('请选择科目'), findsNothing);
    await tester.tapText('存入错题本');
    expect(repo.mistake, ('one', 'answer', '数学'));
    expect(find.text('已存入错题本'), findsOneWidget);
  });

  testWidgets('复制/分享 toast 文案照原站，分享无系统面板退回复制', (tester) async {
    await pumpCard(tester);
    await complete(tester);
    await tester.tapText('复制');
    expect(platform.copied, '原回答');
    expect(find.text('已复制'), findsOneWidget);

    platform.copyFails = true;
    await tester.tapText('复制');
    expect(find.text('复制失败'), findsOneWidget);

    platform.copyFails = false;
    platform.shareUnsupported = true;
    await tester.tapText('分享');
    expect(find.text('已复制，去别处粘贴分享'), findsOneWidget);

    platform.copyFails = true;
    await tester.tapText('分享');
    expect(find.text('分享失败'), findsOneWidget);

    // Web 无 navigator.share 抛 TypeError 同样退回复制；
    // 用户取消 AbortError 静默不复制不提示。
    platform.copyFails = false;
    platform.shareUnsupported = false;
    platform.copied = null;
    platform.shareError = StateError('navigator.share is not a function');
    await tester.tapText('分享');
    expect(platform.copied, '原回答');
    expect(find.text('已复制，去别处粘贴分享'), findsOneWidget);
    platform.copied = null;
    platform.shareError = StateError('AbortError: Share canceled');
    await tester.tapText('分享');
    expect(platform.copied, isNull);
  });

  testWidgets('直接回答只在打字机中出现，跳过显全文；流式中无此按钮', (tester) async {
    await pumpCard(tester);
    chat.send('原题');
    await tester.pump();
    repo.streams.last.add(const AssistantToken('流式部分'));
    await tester.pump();
    expect(find.text('直接回答'), findsNothing);
    repo.streams.last.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'answer',
        text: '流式完整回答',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('直接回答'), findsNothing);
    expect(find.text('复制'), findsOneWidget);

    // 整段回落回答走打字机：6 字/28ms，未打完无操作栏/引用。
    chat.send('第二问');
    await tester.pump();
    repo.streams.last.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'answer2',
        text: '一二三四五六七八九十甲乙丙丁',
        typewriter: true,
      ),
    );
    await tester.pump();
    expect(find.text('直接回答'), findsOneWidget);
    expect(find.text('一二三四五六七八九十甲乙丙丁'), findsNothing);
    await tester.pump(const Duration(milliseconds: 28));
    expect(find.text('一二三四五六'), findsOneWidget);
    await tester.tap(find.text('直接回答'));
    await tester.pump();
    expect(find.text('一二三四五六七八九十甲乙丙丁'), findsOneWidget);
    expect(find.text('直接回答'), findsNothing);
    expect(find.text('复制'), findsWidgets);
  });

  testWidgets('候选按 citationStatus 门控：verified 不展示候选块', (tester) async {
    await pumpCard(tester);
    await complete(
      tester,
      candidates: const [KbCitation(book: '化学必修一', page: 5)],
      citationStatus: 'verified',
    );
    expect(find.text('检索候选材料（未确认引用）'), findsNothing);
  });

  testWidgets('错误态常驻报错文案，无重试行', (tester) async {
    await pumpCard(tester);
    chat.send('原题');
    await tester.pump();
    repo.streams.last.add(
      const AssistantError(AssistantFailure.failed, message: '本次回答生成异常，请重试'),
    );
    await tester.pumpAndSettle();
    expect(find.text('本次回答生成异常，请重试'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(find.text('复制'), findsNothing);
  });
}
