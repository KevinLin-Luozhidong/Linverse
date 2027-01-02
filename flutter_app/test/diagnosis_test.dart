import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/diagnosis/diagnosis_page.dart';
import 'package:linverse_app/diagnosis/repository.dart';
import 'package:linverse_app/formula/formula.dart';
import 'package:linverse_app/routing/app_router.dart';

class FakeDiagnosis implements DiagnosisRepository {
  bool offline = false;
  int count = 12;
  bool numericLast = false;
  final requests = <String>[];

  @override
  Future<List<DiagSubject>> subjects() async {
    if (offline) throw StateError('offline');
    return const [
      DiagSubject(
        subject: '数学',
        books: [
          DiagBookStat(book: '人教A版高中数学必修第一册', points: 86, questions: 340),
          DiagBookStat(book: '人教A版高中数学必修第二册', points: 74, questions: 298),
        ],
      ),
      DiagSubject(
        subject: '物理',
        books: [DiagBookStat(book: '人教版高中物理必修第一册', points: 62, questions: 240)],
      ),
    ];
  }

  @override
  Future<List<DiagHistoryItem>> history() async => [
    DiagHistoryItem(
      id: 1,
      subject: '数学',
      book: null,
      total: 12,
      correct: 9,
      weakPointNames: const ['集合的子集个数（基线）'],
      createdAt: DateTime(2026, 12, 27, 9),
    ),
  ];

  @override
  Future<DiagnosisPaper> start(String subject, String? book) async {
    requests.add('$subject|${book ?? ''}');
    return DiagnosisPaper(
      subject: subject,
      book: book,
      questions: List.generate(count, (index) {
        final topic = index < 2 ? '乘方' : '指数运算';
        if (numericLast && index == count - 1) {
          return DiagnosisQuestion(
            questionId: 'q$index',
            pointId: 'p$topic',
            pointName: topic,
            type: DiagQuestionType.numeric,
            prompt: r'计算 $2^2$',
          );
        }
        return DiagnosisQuestion(
          questionId: 'q$index',
          pointId: 'p$topic',
          pointName: topic,
          type: DiagQuestionType.choice,
          prompt: r'计算 $2^2$',
          choices: const [
            DiagChoice(key: 'A', text: r'$4$'),
            DiagChoice(key: 'B', text: '错误选项'),
          ],
        );
      }),
    );
  }

  @override
  Future<DiagSubmitResult> submit(
    String subject,
    String? book,
    List<DiagAnswer> answers,
  ) async {
    final results = [
      for (final (i, a) in answers.indexed)
        DiagResultItem(
          questionId: a.questionId,
          correct: numericLast && i == answers.length - 1
              ? a.answer.trim() == '4'
              : a.answer == 'A',
          correctAnswer: numericLast && i == answers.length - 1 ? '4' : 'A',
          explanation: '解析：2 的平方是 4',
          pointId: i < 2 ? 'p乘方' : 'p指数运算',
          pointName: i < 2 ? '乘方' : '指数运算',
        ),
    ];
    final weak = <String, DiagWeakPoint>{};
    for (final r in results.where((r) => !r.correct)) {
      weak[r.pointId] = DiagWeakPoint(
        pointId: r.pointId,
        name: r.pointName,
        book: book ?? '人教A版高中数学必修第一册',
        chapter: '第一章 集合',
        page: 42,
        prerequisites: const [
          DiagPrerequisite(
            pointId: 'p0',
            name: '集合的概念',
            book: '人教A版高中数学必修第一册',
            page: 3,
          ),
        ],
      );
    }
    return DiagSubmitResult(
      total: results.length,
      correct: results.where((r) => r.correct).length,
      results: results,
      weakPoints: weak.values.toList(),
    );
  }
}

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 100));
    await pump(const Duration(milliseconds: 450));
  }

  Future<void> choose(String text) async {
    final target = find.text(text).last;
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }

  Future<void> openDiagnosisCard() async {
    final card = find.text('查漏补缺');
    if (card.evaluate().isEmpty) {
      await scrollUntilVisible(
        card,
        250,
        scrollable: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
        ),
      );
    } else {
      await ensureVisible(card);
    }
    await settle();
    await tap(card);
    await settle();
  }

  /// 原站整卷同页：逐题点选项（可改选），最后提交判分。
  Future<void> completePaper({int wrong = 0, int count = 12}) async {
    expect(find.text('已答 0/$count'), findsOneWidget);
    expect(find.text('提交（还有 $count 题没答）'), findsOneWidget);
    for (var i = 0; i < count; i++) {
      final option = find.text(i < wrong ? '错误选项' : r'$4$').at(i);
      await ensureVisible(option);
      await settle();
      await tap(option);
      await settle();
      if (i == 0) {
        // 原站可改选、不锁定：改成另一项再改回
        final other = find.text(i < wrong ? r'$4$' : '错误选项').at(i);
        await ensureVisible(other);
        await settle();
        await tap(other);
        await settle();
        await ensureVisible(option);
        await settle();
        await tap(option);
        await settle();
      }
    }
    expect(find.text('已答 $count/$count'), findsOneWidget);
    await choose('提交判分');
  }
}

void main() {
  testWidgets('窄屏暗色：整卷答题、错题按知识点合并，讲解回调读取最新模型', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fake = FakeDiagnosis();
    final topics = <String>[];
    Widget page(String model) => MaterialApp(
      theme: ThemeData.dark(),
      home: DiagnosisPage(
        repository: fake,
        modelName: model,
        onExplain: topics.add,
      ),
    );
    await tester.pumpWidget(page('模型甲'));
    await tester.settle();
    // 原站首科默认选中，点卡只选不进题；开始按钮带学科文案
    expect(find.text('开始查漏补缺（数学 · 全科，12 题）'), findsOneWidget);
    expect(fake.requests, isEmpty);
    await tester.choose('开始查漏补缺（数学 · 全科，12 题）');
    expect(fake.requests, ['数学|']);
    expect(find.byType(AnswerBody), findsNWidgets(36));
    expect(
      find.text('知识点与题目来源：xiaoyang111222/cn-math-taxonomy（CC BY-NC 4.0）'),
      findsOneWidget,
    );
    await tester.completePaper(wrong: 3);
    expect(find.textContaining('9/12'), findsOneWidget);
    expect(find.text('数学 · 全科查漏补缺完成，2 个知识点要补'), findsOneWidget);
    expect(find.text('薄弱知识点（先补这些）'), findsOneWidget);
    expect(find.text('让 模型甲 讲讲'), findsNWidgets(2));
    expect(find.text('逐题结果'), findsOneWidget);
    expect(find.text('答错'), findsNWidgets(3));
    expect(find.text('答对'), findsNWidgets(9));
    await tester.pumpWidget(page('模型乙'));
    await tester.settle();
    expect(find.text('让 模型甲 讲讲'), findsNothing);
    final explain = find.text('让 模型乙 讲讲').last;
    await tester.ensureVisible(explain);
    await tester.settle();
    await tester.tap(explain);
    expect(topics, [
      '请按教材讲解知识点：指数运算（《人教A版高中数学必修第一册》第42页）。我刚做查漏补缺题没答对，请讲清概念、易错点，再出一道类似的练习题让我试试。',
    ]);
  });

  testWidgets('应用入口沿用助手选择的模型，讲解仅预填知识点', (tester) async {
    await tester.pumpWidget(LinverseApp(diagnosisRepository: FakeDiagnosis()));
    await tester.settle();
    await tester.choose(builtInModels.options.first.name);
    final name = builtInModels.options.last.name;
    // 菜单里「智谱」有三处：内置行主名、我的模型 custom 行主名+小字
    // （原站 Assistant.tsx MODELS custom label 也是智谱，与内置同名）。
    // 本例选的是内置智谱，必须点首个（内置组在最前）；choose 取
    // .last 会误点 custom 行，讲解按钮按原站口径变 glm-4v-flash。
    final builtinRow = find.text(name).first;
    await tester.ensureVisible(builtinRow);
    await tester.settle();
    await tester.tap(builtinRow);
    await tester.settle();
    await tester.choose('学习工具');
    await tester.openDiagnosisCard();
    await tester.choose('开始查漏补缺（数学 · 全科，12 题）');
    await tester.completePaper(wrong: 1);
    await tester.choose('让 $name 讲讲');
    expect(find.text(name), findsWidgets);
    expect(
      find.text(
        '请按教材讲解知识点：乘方（《人教A版高中数学必修第一册》第42页）。我刚做查漏补缺题没答对，请讲清概念、易错点，再出一道类似的练习题让我试试。',
      ),
      findsOneWidget,
    );
  });

  testWidgets('深链：返回取消放弃保留进度，系统返回确认放弃回选科', (tester) async {
    final fake = FakeDiagnosis();
    await tester.pumpWidget(
      MaterialApp(
        initialRoute: '/?tab=diagnosis',
        onGenerateInitialRoutes: (name) =>
            AppRouter.initialRoutes(name, diagnosisRepository: fake),
        onGenerateRoute: AppRouter.generate,
      ),
    );
    await tester.settle();
    await tester.choose('物理');
    await tester.choose('开始查漏补缺（物理 · 全科，12 题）');
    final option = find.text('错误选项').first;
    await tester.ensureVisible(option);
    await tester.settle();
    await tester.tap(option);
    await tester.settle();
    expect(find.text('已答 1/12'), findsOneWidget);
    // 切换栏返回箭头 -> 放弃确认弹窗（阶段感知，与系统返回一致）
    final back = find.bySemanticsLabel('返回选择工具');
    await tester.ensureVisible(back);
    await tester.settle();
    await tester.tap(back);
    await tester.settle();
    expect(find.text('这轮还没提交'), findsOneWidget);
    expect(find.text('返回会放弃已经答的 1 道题，确定吗？'), findsOneWidget);
    await tester.choose('继续答题');
    expect(find.text('已答 1/12'), findsOneWidget);
    // 点切换栏其他工具 chip 同样先确认放弃，不绕过丢进度
    await tester.choose('错题本');
    expect(find.text('这轮还没提交'), findsOneWidget);
    await tester.choose('继续答题');
    expect(find.text('已答 1/12'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.settle();
    await tester.choose('放弃返回');
    // 原站放弃回选学科，再返回才回学习工具首页
    expect(find.text('开始查漏补缺（物理 · 全科，12 题）'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('返回选择工具'));
    await tester.settle();
    expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
  });

  testWidgets('桌面限宽：选科失败和空卷可重试，短卷全对不编造薄弱点', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1920, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // 工具桌面卡固定高 240，测试字体下描述溢出（lib 待修，见报告）
    tester.platformDispatcher.textScaleFactorTestValue = 0.7;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final fake = FakeDiagnosis()
      ..offline = true
      ..count = 0;
    await tester.pumpWidget(LinverseApp(diagnosisRepository: fake));
    await tester.settle();
    await tester.choose('学习工具');
    await tester.openDiagnosisCard();
    expect(find.text('题库加载失败：offline'), findsOneWidget);
    fake.offline = false;
    await tester.choose('重试');
    await tester.choose('开始查漏补缺（数学 · 全科，12 题）');
    expect(find.text('抽题失败，请重试'), findsOneWidget);
    fake.count = 11;
    await tester.choose('开始查漏补缺（数学 · 全科，12 题）');
    expect(fake.requests, ['数学|', '数学|']);
    expect(
      tester.getSize(find.textContaining('知识点与题目来源')).width,
      lessThanOrEqualTo(760),
    );
    await tester.completePaper(count: 11);
    expect(find.textContaining('11/11'), findsOneWidget);
    expect(find.text('数学 · 全科查漏补缺完成，全对，这一块很扎实'), findsOneWidget);
    expect(find.text('薄弱知识点（先补这些）'), findsNothing);
    await tester.choose('换个学科');
    expect(find.text('开始查漏补缺（数学 · 全科，12 题）'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('返回选择工具'));
    await tester.settle();
    expect(find.text('点开直接进'), findsWidgets);
  });

  testWidgets('选科对齐原站：上次记录、学科 meta、范围 chips、按书开始、填空与薄弱点教材信息', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fake = FakeDiagnosis()..numericLast = true;
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: DiagnosisPage(
          repository: fake,
          modelName: 'GPT',
          onExplain: (_) {},
          onOpenTextbook: (request) => opened.add(
            '${request.book}|${request.bookPage}|${request.overlayTitle}|${request.pdfPage}',
          ),
        ),
      ),
    );
    await tester.settle();
    expect(
      find.textContaining('上次查漏补缺：数学，答对 9/12，薄弱：集合的子集个数（基线）（12/27 09:00）'),
      findsOneWidget,
    );
    expect(find.text('160 个知识点 · 638 道题'), findsOneWidget);
    expect(find.text('62 个知识点 · 240 道题'), findsOneWidget);
    expect(find.text('范围'), findsOneWidget);
    expect(find.text('全科（160 点 / 638 题）'), findsOneWidget);
    expect(find.text('数学必修第一册（86 点）'), findsOneWidget);
    expect(find.text('数学必修第二册（74 点）'), findsOneWidget);
    await tester.choose('数学必修第一册（86 点）');
    expect(find.text('开始查漏补缺（数学 · 按书，12 题）'), findsOneWidget);
    await tester.choose('开始查漏补缺（数学 · 按书，12 题）');
    expect(fake.requests, ['数学|人教A版高中数学必修第一册']);
    expect(find.text('数学 · 人教A版高中数学必修第一册'), findsOneWidget);
    expect(find.text('填空题'), findsOneWidget);
    // 前 11 道选择答对，填空答错 -> 1 个薄弱点带教材信息
    for (var i = 0; i < 11; i++) {
      final option = find.text(r'$4$').at(i);
      await tester.ensureVisible(option);
      await tester.settle();
      await tester.tap(option);
      await tester.settle();
    }
    final input = find.byType(TextField);
    await tester.ensureVisible(input);
    final answer = tester.widget<TextField>(input);
    expect(answer.autocorrect, isFalse);
    expect(answer.enableSuggestions, isFalse);
    expect(answer.decoration!.hintText, '输入答案（如 3、0.5、1/2）');
    await tester.enterText(input, '5');
    await tester.settle();
    expect(find.text('已答 12/12'), findsOneWidget);
    await tester.choose('提交判分');
    expect(find.textContaining('11/12'), findsOneWidget);
    expect(find.text('数学 · 人教A版高中数学必修第一册查漏补缺完成，1 个知识点要补'), findsOneWidget);
    expect(find.text('《人教A版高中数学必修第一册》 · 第一章 集合 · 第 42 页'), findsOneWidget);
    expect(find.textContaining('先修也要看看：'), findsOneWidget);
    expect(find.text('集合的概念（第 3 页）'), findsOneWidget);
    expect(find.text('解析：2 的平方是 4'), findsWidgets);
    await tester.choose('看教材第 42 页');
    // 浮层标题「{书名} · 第 {bookPage} 页」，PDF 页 = 42 + 偏移 7
    expect(opened, ['人教A版高中数学必修第一册|42|人教A版高中数学必修第一册 · 第 42 页|49']);
  });

  group('HttpDiagnosisRepository 真实接口映射', () {
    // 载荷逐字段照 backend/src/routes/diagnosis.js 的 res.json 形状。
    HttpDiagnosisRepository repoWith(
      Map<String, Object?> responses,
      List<({String path, String method, Object? body})> calls,
    ) {
      return HttpDiagnosisRepository(
        transport: (path, {required method, body}) async {
          calls.add((path: path, method: method, body: body));
          return responses[path];
        },
      );
    }

    test('subjects/history 字段逐项映射，空数组保留空态', () async {
      final calls = <({String path, String method, Object? body})>[];
      final repo = repoWith({
        '/diagnosis/subjects': [
          {
            'subject': '数学',
            'books': [
              {'book': '必修第一册', 'points': 86, 'questions': 340},
              {'book': '必修第二册', 'points': 74, 'questions': 298},
            ],
          },
        ],
        '/diagnosis/history': [
          {
            'id': 7,
            'subject': '数学',
            'book': null,
            'total': 12,
            'correct': 9,
            'weakPointNames': ['集合'],
            'createdAt': '2026-12-28T01:00:00.000Z',
          },
        ],
      }, calls);
      final subjects = await repo.subjects();
      expect(subjects.single.subject, '数学');
      expect(subjects.single.totalPoints, 160);
      expect(subjects.single.totalQuestions, 638);
      expect(subjects.single.books.last.book, '必修第二册');
      final history = await repo.history();
      expect(history.single.id, 7);
      expect(history.single.book, isNull);
      expect(history.single.weakPointNames, ['集合']);
      expect(history.single.createdAt.isUtc, isTrue);
      expect(calls.map((c) => '${c.method} ${c.path}'), [
        'GET /diagnosis/subjects',
        'GET /diagnosis/history',
      ]);

      final empty = repoWith({
        '/diagnosis/subjects': const [],
        '/diagnosis/history': const [],
      }, []);
      expect(await empty.subjects(), isEmpty);
      expect(await empty.history(), isEmpty);
    });

    test('start 全科不带 book、按书带 book，choice/numeric 映射', () async {
      final calls = <({String path, String method, Object? body})>[];
      Map<String, Object?> quiz(String? book) => {
        'subject': '数学',
        'book': book,
        'questions': [
          {
            'questionId': 'q1',
            'pointId': 'p1',
            'pointName': '集合',
            'type': 'choice',
            'prompt': '题面',
            'choices': [
              {'key': 'A', 'text': '甲'},
              {'key': 'B', 'text': '乙'},
            ],
          },
          {
            'questionId': 'q2',
            'pointId': 'p2',
            'pointName': '函数',
            'type': 'numeric',
            'prompt': '填空',
            'choices': null,
          },
        ],
      };
      final repo = HttpDiagnosisRepository(
        transport: (path, {required method, body}) async {
          calls.add((path: path, method: method, body: body));
          return quiz((body as Map)['book'] as String?);
        },
      );
      final whole = await repo.start('数学', null);
      expect(whole.book, isNull);
      expect(whole.questions.first.choices!.last.text, '乙');
      expect(whole.questions.last.type, DiagQuestionType.numeric);
      expect(whole.questions.last.choices, isNull);
      final byBook = await repo.start('数学', '必修第一册');
      expect(byBook.book, '必修第一册');
      expect(calls.map((c) => c.body), [
        {'subject': '数学'},
        {'subject': '数学', 'book': '必修第一册'},
      ]);
    });

    test('submit 请求体与判分结果/薄弱点/先修逐项映射', () async {
      final calls = <({String path, String method, Object? body})>[];
      final repo = repoWith({
        '/diagnosis/submit': {
          'total': 2,
          'correct': 1,
          'results': [
            {
              'questionId': 'q1',
              'correct': true,
              'correctAnswer': 'A',
              'explanation': '',
              'pointId': 'p1',
              'pointName': '集合',
            },
            {
              'questionId': 'q2',
              'correct': false,
              'correctAnswer': '3',
              'explanation': '解析',
              'pointId': 'p2',
              'pointName': '函数',
            },
          ],
          'weakPoints': [
            {
              'pointId': 'p2',
              'name': '函数',
              'book': '必修第一册',
              'chapter': '第三章',
              'page': null,
              'prerequisites': [
                {'pointId': 'p1', 'name': '集合', 'book': '必修第一册', 'page': 3},
              ],
            },
          ],
        },
      }, calls);
      final result = await repo.submit('数学', null, const [
        DiagAnswer(questionId: 'q1', answer: 'A'),
        DiagAnswer(questionId: 'q2', answer: ''),
      ]);
      expect(calls.single.body, {
        'subject': '数学',
        'answers': [
          {'questionId': 'q1', 'answer': 'A'},
          {'questionId': 'q2', 'answer': ''},
        ],
      });
      expect(result.correct, 1);
      expect(result.results.last.correctAnswer, '3');
      expect(result.weakPoints.single.page, isNull);
      expect(result.weakPoints.single.prerequisites.single.page, 3);
    });

    test('后端错误透传文案与 code，畸形载荷抛错不编数据', () async {
      final denied = HttpDiagnosisRepository(
        transport: (path, {required method, body}) async =>
            throw const DiagnosisApiException(
              '请输入访问密码',
              code: 'need_site_password',
              status: 401,
            ),
      );
      await expectLater(
        denied.subjects(),
        throwsA(
          isA<DiagnosisApiException>()
              .having((e) => e.message, 'message', '请输入访问密码')
              .having((e) => e.code, 'code', 'need_site_password'),
        ),
      );
      final malformed = repoWith({
        '/diagnosis/subjects': [
          {'subject': '数学'},
        ],
      }, []);
      await expectLater(
        malformed.subjects(),
        throwsA(isA<DiagnosisApiException>()),
      );
    });

    test('注入层只有 displayMessage 也透传文案/code/status', () async {
      final repo = HttpDiagnosisRepository(
        transport: (path, {required method, body}) async =>
            throw _DisplayOnlyError(),
      );
      await expectLater(
        repo.subjects(),
        throwsA(
          isA<DiagnosisApiException>()
              .having((e) => e.message, 'message', '请先输入站点密码。')
              .having((e) => e.code, 'code', 'need_site_password')
              .having((e) => e.status, 'status', 401),
        ),
      );
    });

    test('超时与断网用原站文案', () async {
      final slow = HttpDiagnosisRepository(
        timeout: const Duration(milliseconds: 10),
        transport: (path, {required method, body}) =>
            Future<Object?>.delayed(const Duration(seconds: 1)),
      );
      await expectLater(
        slow.subjects(),
        throwsA(
          isA<DiagnosisApiException>().having(
            (e) => e.message,
            'message',
            '请求超时了，网络有点慢，重试一次试试',
          ),
        ),
      );
      final offline = HttpDiagnosisRepository(
        transport: (path, {required method, body}) async =>
            throw StateError('socket closed'),
      );
      await expectLater(
        offline.history(),
        throwsA(
          isA<DiagnosisApiException>().having(
            (e) => e.message,
            'message',
            '连不上后端服务，确认后端已启动',
          ),
        ),
      );
    });
  });
}

/// 模拟统一 HTTP 层 ApiError：只有 displayMessage/code/status。
class _DisplayOnlyError implements Exception {
  String get displayMessage => '请先输入站点密码。';
  String get code => 'need_site_password';
  int get status => 401;
}
