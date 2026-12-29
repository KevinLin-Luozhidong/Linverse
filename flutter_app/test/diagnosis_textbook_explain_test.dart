import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/diagnosis/diagnosis_page.dart';
import 'package:linverse_app/diagnosis/repository.dart';
import 'package:linverse_app/platform/local_storage.dart';

/// 查漏看教材/讲讲批次：对照原站 Diagnosis.tsx:128-165,313-345,399-415、
/// Kb.tsx:15-49 KB_PDF、Assistant.tsx:525-529、api.ts:654-746。
class _FakeRepo implements DiagnosisRepository {
  _FakeRepo(this.weakPoints);

  final List<DiagWeakPoint> weakPoints;

  @override
  Future<List<DiagSubject>> subjects() async => const [
    DiagSubject(
      subject: '数学',
      books: [DiagBookStat(book: '人教A版高中数学必修第一册', points: 86, questions: 340)],
    ),
  ];

  @override
  Future<List<DiagHistoryItem>> history() async => const [];

  @override
  Future<DiagnosisPaper> start(String subject, String? book) async =>
      DiagnosisPaper(
        subject: subject,
        book: book,
        questions: List.generate(
          12,
          (i) => DiagnosisQuestion(
            questionId: 'q$i',
            pointId: 'p$i',
            pointName: '知识点$i',
            type: DiagQuestionType.choice,
            prompt: '题面$i',
            choices: const [
              DiagChoice(key: 'A', text: '甲'),
              DiagChoice(key: 'B', text: '乙'),
            ],
          ),
        ),
      );

  @override
  Future<DiagSubmitResult> submit(
    String subject,
    String? book,
    List<DiagAnswer> answers,
  ) async => DiagSubmitResult(
    total: 12,
    correct: 11,
    results: [
      for (final a in answers)
        DiagResultItem(
          questionId: a.questionId,
          correct: true,
          correctAnswer: 'A',
          explanation: '',
          pointId: 'p',
          pointName: '知识点',
        ),
    ],
    weakPoints: weakPoints,
  );
}

const _weakPoints = [
  DiagWeakPoint(
    pointId: 'w1',
    name: '集合的子集',
    book: '人教A版高中数学必修第一册',
    chapter: '第一章 集合',
    page: 42,
    prerequisites: [
      DiagPrerequisite(
        pointId: 'p1',
        name: '集合的概念',
        book: '人教A版高中数学必修第一册',
        page: 3,
      ),
      DiagPrerequisite(
        pointId: 'p2',
        name: '函数的概念',
        book: '人教A版高中数学必修第二册',
        page: 10,
      ),
    ],
  ),
  // 该书不在 KB_PDF 白名单：有页码也不显看教材、先修不成链接
  DiagWeakPoint(
    pointId: 'w2',
    name: '教辅知识点',
    book: '某教辅书',
    chapter: '',
    page: 10,
    prerequisites: [
      DiagPrerequisite(pointId: 'p3', name: '无书先修', book: '某教辅书', page: 5),
      DiagPrerequisite(
        pointId: 'p4',
        name: '跨书先修',
        book: '人教版高中物理必修第一册',
        page: 7,
      ),
      DiagPrerequisite(pointId: 'p5', name: '无页先修', book: '某教辅书', page: null),
      DiagPrerequisite(
        pointId: 'p6',
        name: '跨书无页',
        book: '人教版高中物理必修第一册',
        page: null,
      ),
    ],
  ),
  // 页码待核：不显看教材，讲讲问题只带书名
  DiagWeakPoint(
    pointId: 'w3',
    name: '待核知识点',
    book: '人教A版高中数学必修第一册',
    chapter: '第二章',
    page: null,
    prerequisites: [],
  ),
];

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 100));
    await pump(const Duration(milliseconds: 450));
  }

  Future<void> tapText(String text, {bool last = false}) async {
    final target = last ? find.text(text).last : find.text(text).first;
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }

  Future<void> toResult() async {
    await settle();
    await tapText('开始查漏补缺（数学 · 全科，12 题）');
    await tapText('提交（还有 12 题没答）');
    expect(find.text('薄弱知识点（先补这些）'), findsOneWidget);
  }
}

Widget _page({
  DiagnosisAskModel askModel = const DiagnosisAskModel(providerId: 'gpt'),
  DiagnosisExplainCallback? onExplain,
  DiagnosisOpenTextbookCallback? onOpenTextbook,
  LocalStorage? localStorage,
}) => MaterialApp(
  home: DiagnosisPage(
    repository: _FakeRepo(_weakPoints),
    askModel: askModel,
    // 默认空存储：不读到宿主机真实 localStorage，按钮名只按传参算
    localStorage: localStorage ?? InMemoryLocalStorage(),
    onExplain: onExplain ?? (_) {},
    onOpenTextbook: onOpenTextbook,
  ),
);

void main() {
  group('教材 PDF 目录与打开请求（Kb.tsx KB_PDF / Diagnosis.tsx 浮层）', () {
    test('33 本白名单，偏移/尾页/文件逐本口径', () {
      expect(diagnosisTextbookCatalog.length, 33);
      final math = diagnosisTextbookCatalog['人教A版高中数学必修第一册']!;
      expect(math.file, 'math-b1.pdf');
      expect(math.offset, 7);
      expect(math.lastBookPage, 259);
      // 化学选修2 是唯一偏移 3 的书，生物偏移 9
      expect(diagnosisTextbookCatalog['人教版高中化学选择性必修2 物质结构与性质']!.offset, 3);
      expect(diagnosisTextbookCatalog['人教版高中生物学必修1 分子与细胞']!.offset, 9);
      expect(diagnosisHasTextbookPdf('某教辅书'), isFalse);
      expect(diagnosisTextbookRequest('某教辅书', 10), isNull);
    });

    test('浮层标题与 PDF 页码：书页+偏移，前言跳第 1 页', () {
      final req = diagnosisTextbookRequest('人教A版高中数学必修第一册', 42)!;
      expect(req.overlayTitle, '人教A版高中数学必修第一册 · 第 42 页');
      expect(req.pdfPage, 49);
      expect(req.bookPage, 42);
      expect(req.lastBookPage, 259);
      final preface = diagnosisTextbookRequest('人教A版高中数学必修第一册', 0)!;
      expect(preface.overlayTitle, '人教A版高中数学必修第一册 · 第 0 页');
      expect(preface.pdfPage, 1);
    });
  });

  group('让 X 讲讲按钮名（Diagnosis.tsx:150-165 + api.ts 有效模型名）', () {
    String name(String provider, {String? stored, bool deep = false}) =>
        DiagnosisAskModel(
          providerId: provider,
          storedModelName: stored,
          deepThink: deep,
        ).displayName;

    test('内置：gpt 写 GPT，builtin/zhipu 写智谱', () {
      expect(name('gpt'), 'GPT');
      expect(name('builtin'), '智谱');
      expect(name('zhipu'), '智谱');
    });

    test('自填 Key 写具体模型名，没存过用原站建议值', () {
      expect(name('deepseek'), 'deepseek-flash');
      expect(name('deepseek', stored: 'deepseek-chat'), 'deepseek-chat');
      expect(name('gemini'), 'gemini-2.0-flash');
      expect(name('openai'), 'gpt-4o-mini');
      // custom 没存模型名兜底后端默认，不写供应商类名「自定义」
      expect(name('custom'), 'glm-4v-flash');
      expect(name('custom', stored: 'llama3'), 'llama3');
      expect(name('unknown-provider'), 'AI');
    });

    test('深度思考切推理模型，已是推理模型不切', () {
      expect(name('openai', deep: true), 'o3');
      expect(name('openai', stored: 'o3-mini', deep: true), 'o3-mini');
      expect(name('gemini', deep: true), 'gemini-2.5-flash');
      expect(
        name('gemini', stored: 'gemini-2.5-pro', deep: true),
        'gemini-2.5-pro',
      );
      // DeepSeek/智谱思考是请求参数，名字不变
      expect(name('deepseek', deep: true), 'deepseek-flash');
      expect(
        name('custom', stored: 'glm-4v-flash', deep: true),
        'glm-4v-flash',
      );
    });

    test('别家模型名串名下自愈回建议值，custom 不校验', () {
      expect(name('deepseek', stored: 'glm-4v-flash'), 'deepseek-flash');
      expect(name('openai', stored: 'deepseek-flash'), 'gpt-4o-mini');
      expect(name('custom', stored: 'deepseek-flash'), 'deepseek-flash');
    });

    test('存储现读解析：deepThink 认存储、模型名认存储原值、custom 类名丢弃', () {
      // 宿主没传 deepThink，存储 linverse.deepThink=1 → OpenAI 切 o3
      expect(
        resolveDiagnosisAskModel(
          const DiagnosisAskModel(
            providerId: 'openai',
            storedModelName: 'gpt-4o-mini',
          ),
          storedDeepThink: true,
        ).displayName,
        'o3',
      );
      // 存储原值优先于宿主传参（custom 存了 llama3，传参是类名也不用）
      expect(
        resolveDiagnosisAskModel(
          const DiagnosisAskModel(providerId: 'custom', storedModelName: '智谱'),
          storedDeepThink: false,
          rawStoredModelName: 'llama3',
          customName: '智谱',
        ).displayName,
        'llama3',
      );
      // custom 没存模型名、宿主传类名（菜单主名）→ 丢弃走 glm-4v-flash
      for (final className in ['智谱', '自定义', '硅基流动']) {
        expect(
          resolveDiagnosisAskModel(
            DiagnosisAskModel(providerId: 'custom', storedModelName: className),
            storedDeepThink: false,
            customName: className,
          ).displayName,
          'glm-4v-flash',
          reason: className,
        );
      }
      // 存储没记录、宿主传真模型名 → 用传参
      expect(
        resolveDiagnosisAskModel(
          const DiagnosisAskModel(
            providerId: 'custom',
            storedModelName: 'my-model',
          ),
          storedDeepThink: false,
          customName: '自定义',
        ).displayName,
        'my-model',
      );
    });
  });

  group('预填问题与草稿追加（askGpt / Assistant.tsx:526）', () {
    test('问题带书名页码，页码待核只带书名', () {
      expect(
        diagnosisExplainQuestion(_weakPoints[0]),
        '请按教材讲解知识点：集合的子集（《人教A版高中数学必修第一册》第42页）。'
        '我刚做查漏补缺题没答对，请讲清概念、易错点，再出一道类似的练习题让我试试。',
      );
      expect(
        diagnosisExplainQuestion(_weakPoints[2]),
        '请按教材讲解知识点：待核知识点（《人教A版高中数学必修第一册》）。'
        '我刚做查漏补缺题没答对，请讲清概念、易错点，再出一道类似的练习题让我试试。',
      );
    });

    test('已有草稿追加不覆盖，无草稿直接填', () {
      expect(appendDiagnosisExplainDraft('', '问题'), '问题');
      expect(appendDiagnosisExplainDraft('  \n', '问题'), '问题');
      expect(appendDiagnosisExplainDraft('草稿', '问题'), '草稿\n\n问题');
      // 草稿原文不改（尾随空格保留），只空两行分隔
      expect(appendDiagnosisExplainDraft('草稿 ', '问题'), '草稿 \n\n问题');
    });
  });

  testWidgets('结果薄弱点：教材信息完整，看教材/先修按有无 PDF 出现，点击请求正确', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final opened = <DiagnosisTextbookRequest>[];
    final topics = <String>[];
    await tester.pumpWidget(
      _page(onExplain: topics.add, onOpenTextbook: opened.add),
    );
    await tester.toResult();

    // 薄弱点教材信息：书/章节/页，章节空省略，页码待核
    expect(find.text('《人教A版高中数学必修第一册》 · 第一章 集合 · 第 42 页'), findsOneWidget);
    expect(find.text('《某教辅书》 · 第 10 页'), findsOneWidget);
    expect(find.text('《人教A版高中数学必修第一册》 · 第二章 · 页码待核'), findsOneWidget);

    // 看教材：只有有 PDF 且有页码的 w1 显，w2 无 PDF、w3 无页码都不显
    expect(find.text('看教材第 42 页'), findsOneWidget);
    expect(find.text('看教材第 10 页'), findsNothing);
    expect(find.text('让 GPT 讲讲'), findsNWidgets(3));

    // 先修文案：同书（第 n 页）、跨书（《书》第 n 页）、无页码形态
    expect(find.text('集合的概念（第 3 页）'), findsOneWidget);
    expect(find.text('函数的概念（《人教A版高中数学必修第二册》第 10 页）'), findsOneWidget);
    expect(find.text('无书先修（第 5 页）'), findsOneWidget);
    expect(find.text('跨书先修（《人教版高中物理必修第一册》第 7 页）'), findsOneWidget);
    expect(find.text('无页先修'), findsOneWidget);
    expect(find.text('跨书无页（《人教版高中物理必修第一册》）'), findsOneWidget);

    // 无 PDF 的先修是纯文本，点它不开教材
    await tester.tapText('无书先修（第 5 页）');
    expect(opened, isEmpty);

    // 先修链接：同书第 3 页 -> PDF 第 10 页，标题带书名页码
    await tester.tapText('集合的概念（第 3 页）');
    expect(opened.single.overlayTitle, '人教A版高中数学必修第一册 · 第 3 页');
    expect(opened.single.pdfPage, 10);

    // 跨书先修链接：物理必修一偏移 5，第 7 页 -> PDF 第 12 页
    await tester.tapText('跨书先修（《人教版高中物理必修第一册》第 7 页）');
    expect(opened.last.overlayTitle, '人教版高中物理必修第一册 · 第 7 页');
    expect(opened.last.pdfPage, 12);
    expect(opened.last.file, 'phys-b1.pdf');

    // 看教材第 42 页 -> PDF 第 49 页
    await tester.tapText('看教材第 42 页');
    expect(opened.last.overlayTitle, '人教A版高中数学必修第一册 · 第 42 页');
    expect(opened.last.pdfPage, 49);

    // 讲讲连点两次都发预填（宿主 nonce 追加），诊断结果状态保留
    await tester.tapText('让 GPT 讲讲', last: true);
    await tester.tapText('让 GPT 讲讲', last: true);
    expect(topics, hasLength(2));
    expect(topics.first, diagnosisExplainQuestion(_weakPoints[2]));
    expect(find.text('薄弱知识点（先补这些）'), findsOneWidget);
    expect(find.textContaining('11/12'), findsOneWidget);
  });

  testWidgets('未注入 onOpenTextbook 时看教材仍按原站条件出现（不靠隐藏掩盖未接线）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_page());
    await tester.toResult();
    expect(find.text('看教材第 42 页'), findsOneWidget);
    expect(find.text('看教材第 10 页'), findsNothing);
  });

  testWidgets('模型/深度思考/自定义名变化时按钮名实时变，结果状态保留', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _page(
        askModel: const DiagnosisAskModel(
          providerId: 'openai',
          storedModelName: 'gpt-4o-mini',
        ),
      ),
    );
    await tester.toResult();
    expect(find.text('让 gpt-4o-mini 讲讲'), findsNWidgets(3));

    // 开深度思考：OpenAI 切 o3，结果页不丢
    await tester.pumpWidget(
      _page(
        askModel: const DiagnosisAskModel(
          providerId: 'openai',
          storedModelName: 'gpt-4o-mini',
          deepThink: true,
        ),
      ),
    );
    await tester.settle();
    expect(find.text('让 o3 讲讲'), findsNWidgets(3));
    expect(find.textContaining('11/12'), findsOneWidget);

    // 切自定义模型名 / custom 没存名兜底
    await tester.pumpWidget(
      _page(
        askModel: const DiagnosisAskModel(
          providerId: 'custom',
          storedModelName: 'my-model',
        ),
      ),
    );
    await tester.settle();
    expect(find.text('让 my-model 讲讲'), findsNWidgets(3));
    await tester.pumpWidget(
      _page(askModel: const DiagnosisAskModel(providerId: 'custom')),
    );
    await tester.settle();
    expect(find.text('让 glm-4v-flash 讲讲'), findsNWidgets(3));
    expect(find.text('薄弱知识点（先补这些）'), findsOneWidget);
  });

  testWidgets('按钮名现读本机存储：deepThink 与 custom 原值不靠宿主传参', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // 原站口径：linverse.deepThink=1 + aiModelsByProfile 原值；
    // 宿主只传供应商和菜单类名，按钮名仍按存储算
    final storage = InMemoryLocalStorage({
      'linverse.profileId': '1001',
      'linverse.deepThink': '1',
      'linverse.aiModelsByProfile': '{"1001":{"openai":"gpt-4o-mini"}}',
    });
    await tester.pumpWidget(
      _page(
        askModel: const DiagnosisAskModel(providerId: 'openai'),
        localStorage: storage,
      ),
    );
    await tester.toResult();
    expect(find.text('让 o3 讲讲'), findsNWidgets(3));

    // custom：存储没存模型名、宿主传类名「智谱」→ glm-4v-flash；
    // 存储写入原值后重建即变（现读，不缓存）
    await tester.pumpWidget(
      _page(
        askModel: const DiagnosisAskModel(
          providerId: 'custom',
          storedModelName: '智谱',
        ),
        localStorage: storage,
      ),
    );
    await tester.settle();
    expect(find.text('让 glm-4v-flash 讲讲'), findsNWidgets(3));
    storage.write('linverse.aiModelsByProfile', '{"1001":{"custom":"llama3"}}');
    await tester.pumpWidget(
      _page(
        askModel: const DiagnosisAskModel(
          providerId: 'custom',
          storedModelName: '智谱',
        ),
        localStorage: storage,
      ),
    );
    await tester.settle();
    expect(find.text('让 llama3 讲讲'), findsNWidgets(3));
    expect(find.text('薄弱知识点（先补这些）'), findsOneWidget);
  });
}
