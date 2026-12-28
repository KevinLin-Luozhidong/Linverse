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
  Future<void> choose(String text) async {
    final target = find.text(text);
    await ensureVisible(target);
    await pumpAndSettle();
    await tap(target);
    await pumpAndSettle();
  }

  Future<void> completePaper({int wrong = 0}) async {
    for (var number = 1; number <= 12; number++) {
      expect(find.text('数学 · 第 $number / 12 题'), findsOneWidget);
      await choose(number <= wrong ? '错误选项' : r'$4$');
      expect(
        find.text(number <= wrong ? '回答错误，正确选项已标出' : '回答正确'),
        findsOneWidget,
      );
      expect(
        widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
            .value,
        number / 12,
      );
      if (number == 1) {
        await choose(number <= wrong ? r'$4$' : '错误选项');
      }
      await choose(number == 12 ? '查看结果' : '下一题');
    }
  }
}

void main() {
  testWidgets('窄屏暗色：判分锁定、错题按知识点合并，讲解回调读取最新模型', (tester) async {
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
    await tester.pumpAndSettle();
    await tester.choose('数学');
    expect(fake.requests, ['数学']);
    expect(find.byType(AnswerBody), findsNWidgets(3));
    expect(find.text('CC BY-NC 4.0 · 测试题库 · 作者甲'), findsOneWidget);
    await tester.completePaper(wrong: 3);
    expect(find.text('数学 · 答对 9 / 12 题'), findsOneWidget);
    expect(find.text('乘方 · 错 2 题'), findsOneWidget);
    expect(find.text('指数运算 · 错 1 题'), findsOneWidget);
    expect(find.text('让模型甲讲讲'), findsNWidgets(2));
    await tester.pumpWidget(page('模型乙'));
    await tester.pumpAndSettle();
    expect(find.text('让模型甲讲讲'), findsNothing);
    await tester.tap(find.text('让模型乙讲讲').last);
    expect(topics, ['指数运算']);
  });

  testWidgets('应用入口沿用助手选择的模型，讲解仅预填知识点', (tester) async {
    await tester.pumpWidget(LinverseApp(diagnosisRepository: FakeDiagnosis()));
    await tester.pumpAndSettle();
    await tester.choose(builtInModels.options.first.name);
    final name = builtInModels.options.last.name;
    await tester.choose(name);
    await tester.choose('学习工具');
    await tester.choose('查漏补缺');
    await tester.choose('数学');
    await tester.completePaper(wrong: 1);
    await tester.choose('让$name讲讲');
    expect(find.text(name), findsOneWidget);
    expect(find.text('请讲讲乘方'), findsOneWidget);
  });

  testWidgets('深链：返回键取消放弃保留进度，系统返回确认放弃', (tester) async {
    final fake = FakeDiagnosis();
    await tester.pumpWidget(
      MaterialApp(
        initialRoute: '/?tab=diagnosis',
        onGenerateInitialRoutes: (name) =>
            AppRouter.initialRoutes(name, diagnosisRepository: fake),
        onGenerateRoute: AppRouter.generate,
      ),
    );
    await tester.pumpAndSettle();
    await tester.choose('物理');
    await tester.choose('错误选项');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.choose('继续答题');
    expect(find.text('回答错误，正确选项已标出'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.choose('确认放弃');
    expect(find.text('我的学习工具'), findsOneWidget);
  });

  testWidgets('桌面限宽：选科失败和题量不符均可重试，全对不编造薄弱点', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final fake = FakeDiagnosis()
      ..offline = true
      ..count = 11;
    await tester.pumpWidget(LinverseApp(diagnosisRepository: fake));
    await tester.pumpAndSettle();
    await tester.choose('学习工具');
    await tester.choose('查漏补缺');
    expect(find.text('加载失败，请重试'), findsOneWidget);
    fake.offline = false;
    await tester.choose('重试');
    await tester.choose('数学');
    expect(find.text('加载失败，请重试'), findsOneWidget);
    fake.count = 12;
    await tester.choose('重试');
    expect(fake.requests, ['数学', '数学']);
    expect(
      tester.getSize(find.byType(LinearProgressIndicator)).width,
      lessThanOrEqualTo(720),
    );
    await tester.completePaper();
    expect(find.text('数学 · 答对 12 / 12 题'), findsOneWidget);
    expect(find.text('全部答对，本次未发现薄弱点。'), findsOneWidget);
    await tester.choose('返回学习工具');
    expect(find.text('我的学习工具'), findsOneWidget);
  });
}
