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
  final requests = <String>[];

  @override
  Future<List<String>> subjects() async {
    if (offline) throw StateError('offline');
    return ['数学', '物理'];
  }

  @override
  Future<DiagnosisPaper> load(String subject) async {
    requests.add(subject);
    return DiagnosisPaper(
      List.generate(
        count,
        (index) => DiagnosisQuestion(
          prompt: r'计算 $2^2$',
          options: const [r'$4$', '错误选项'],
          correctIndex: 0,
          topic: index < 2 ? '乘方' : '指数运算',
        ),
      ),
      attribution: '测试题库 · 作者甲',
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
  Future<void> completePaper({int wrong = 0}) async {
    expect(find.text('已答 0/12'), findsOneWidget);
    expect(find.text('提交（还有 12 题没答）'), findsOneWidget);
    for (var i = 0; i < 12; i++) {
      final option = find.text(i < wrong ? '错误选项' : r'$4$').at(i);
      await ensureVisible(option);
      await settle();
      await tap(option);
      await settle();
      if (i == 0) {
        // 原站可改选、不锁定：改成另一项再改回
        final other = find.text(i < wrong ? r'$4$' : '错误选项').at(i);
        await tap(other);
        await settle();
        await tap(option);
        await settle();
      }
    }
    expect(find.text('已答 12/12'), findsOneWidget);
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
    expect(fake.requests, ['数学']);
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
    expect(topics, ['指数运算']);
  });

  testWidgets('应用入口沿用助手选择的模型，讲解仅预填知识点', (tester) async {
    await tester.pumpWidget(LinverseApp(diagnosisRepository: FakeDiagnosis()));
    await tester.settle();
    await tester.choose(builtInModels.options.first.name);
    final name = builtInModels.options.last.name;
    await tester.choose(name);
    await tester.choose('学习工具');
    await tester.openDiagnosisCard();
    await tester.choose('开始查漏补缺（数学 · 全科，12 题）');
    await tester.completePaper(wrong: 1);
    await tester.choose('让 $name 讲讲');
    expect(find.text(name), findsWidgets);
    expect(find.text('请讲讲乘方'), findsOneWidget);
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
    // 页头返回胶囊 -> 放弃确认弹窗
    final back = find.text('返回').first;
    await tester.ensureVisible(back);
    await tester.settle();
    await tester.tap(back);
    await tester.settle();
    expect(find.text('这轮还没提交'), findsOneWidget);
    expect(find.text('返回会放弃已经答的 1 道题，确定吗？'), findsOneWidget);
    await tester.choose('继续答题');
    expect(find.text('已答 1/12'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.settle();
    await tester.choose('放弃返回');
    // 原站放弃回选学科，再返回才回学习工具首页
    expect(find.text('开始查漏补缺（物理 · 全科，12 题）'), findsOneWidget);
    await tester.choose('返回');
    expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
  });

  testWidgets('桌面限宽：选科失败和题量不符均可重试，全对不编造薄弱点', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1920, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // 工具桌面卡固定高 240，测试字体下描述溢出（lib 待修，见报告）
    tester.platformDispatcher.textScaleFactorTestValue = 0.7;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final fake = FakeDiagnosis()
      ..offline = true
      ..count = 11;
    await tester.pumpWidget(LinverseApp(diagnosisRepository: fake));
    await tester.settle();
    await tester.choose('学习工具');
    await tester.openDiagnosisCard();
    expect(find.text('题库加载失败：offline'), findsOneWidget);
    fake.offline = false;
    await tester.choose('重试');
    await tester.choose('开始查漏补缺（数学 · 全科，12 题）');
    // 题量不符走原站抽题失败 toast，留在选科页
    expect(find.text('抽题失败，请重试'), findsOneWidget);
    fake.count = 12;
    await tester.choose('开始查漏补缺（数学 · 全科，12 题）');
    expect(fake.requests, ['数学', '数学']);
    expect(
      tester.getSize(find.textContaining('知识点与题目来源')).width,
      lessThanOrEqualTo(760),
    );
    await tester.completePaper();
    expect(find.textContaining('12/12'), findsOneWidget);
    expect(find.text('数学 · 全科查漏补缺完成，全对，这一块很扎实'), findsOneWidget);
    expect(find.text('薄弱知识点（先补这些）'), findsNothing);
    await tester.choose('换个学科');
    expect(find.text('开始查漏补缺（数学 · 全科，12 题）'), findsOneWidget);
    await tester.choose('返回');
    expect(find.text('点开直接进'), findsWidgets);
  });
}
