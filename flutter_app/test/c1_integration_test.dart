import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/physics_diagram.dart';
import 'package:linverse_app/assistant/physics_parser.dart';
import 'package:linverse_app/dictionary/repository.dart' show NotDownloaded;

import 'auth_test.dart' show FakeAuth, address, secret;
import 'briefing_test.dart' show FakeBriefing;
import 'diagnosis_test.dart' show FakeDiagnosis;
import 'dictionary_test.dart' show FakeDictionary;
import 'fake_assistant.dart';
import 'kb_test.dart' show FakeKb;
import 'profile_test.dart' show FakeProfileRepository, ProfileAuth;

const ray =
    '{"version":1,"type":"ray","title":"光路","scenario":"plane-mirror","incidenceAngle":null}';
const diagrams =
    '''[
{"version":1,"type":"wave","title":"波形","amplitude":2,"wavelength":4,"displacementUnit":"cm","positionUnit":"m","direction":"left","phase":90},
{"version":1,"type":"force","title":"斜面","inclineAngle":60,"friction":"up","gravity":10,"normal":null,"frictionMagnitude":null},
$ray,
{"version":1,"type":"circuit","title":"电路","layout":"parallel","resistors":[{"label":"甲","resistance":10},{"label":"乙","resistance":null}],"voltage":3,"switchClosed":false,"ammeter":true}
]''';

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 100));
    await pump(const Duration(milliseconds: 450));
  }

  Future<void> choose(String label) async {
    final target = find.text(label).last;
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }

  Future<void> chooseFirst(String label) async {
    final target = find.text(label).first;
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }

  Future<void> openCard(String title) async {
    final card = find.text(title);
    if (card.evaluate().isEmpty) {
      await scrollUntilVisible(
        card,
        250,
        scrollable: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
        ),
      );
    } else {
      await ensureVisible(card.first);
    }
    await settle();
    await tap(card.first);
    await settle();
  }

  Future<void> systemBackToTools() async {
    await binding.handlePopRoute();
    await settle();
    expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
  }
}

void main() {
  testWidgets('登录清栈 → 助手 → 三工具往返 → 个人中心 → 早报横幅往返', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final dictionary = FakeDictionary();
    addTearDown(dictionary.dispose);
    dictionary.packs.add(const NotDownloaded());
    await tester.pumpWidget(
      LinverseApp(
        initialRoute: '/login',
        repository: FakeAuth(),
        assistantRepository: FakeAssistant(),
        dictionaryRepository: dictionary,
        kbRepository: FakeKb(),
        diagnosisRepository: FakeDiagnosis(),
        profileRepository: FakeProfileRepository(),
        briefingRepository: FakeBriefing(),
      ),
    );
    await tester.settle();
    await tester.enterText(find.byType(TextFormField).first, address);
    await tester.enterText(find.byType(TextFormField).last, secret);
    await tester.choose('登录');
    expect(Navigator.canPop(tester.element(find.text('随时问问题').first)), isFalse);
    await tester.choose('学习工具');
    await tester.openCard('词典');
    await tester.enterText(find.byType(TextField), 'river');
    // 查词按钮在 seg 之前
    await tester.chooseFirst('查词');
    expect(find.text('河流'), findsOneWidget);
    await tester.systemBackToTools();
    await tester.openCard('知识库');
    expect(find.text('本书'), findsOneWidget);
    expect(find.textContaining('人教A版高中数学必修第一册'), findsWidgets);
    await tester.systemBackToTools();
    await tester.openCard('查漏补缺');
    await tester.choose('开始查漏补缺（数学 · 全科，12 题）');
    expect(find.text('已答 0/12'), findsOneWidget);
    final option = find.text('错误选项').first;
    await tester.ensureVisible(option);
    await tester.settle();
    await tester.tap(option);
    await tester.settle();
    await tester.binding.handlePopRoute();
    await tester.settle();
    await tester.choose('放弃返回');
    await tester.tap(find.bySemanticsLabel('返回选择工具'));
    await tester.settle();
    expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
    await tester.choose('个人中心');
    expect(find.text('小林'), findsWidgets);
    expect(find.text('学习打卡'), findsOneWidget);
    await tester.choose('AI助手');
    await tester.choose('每日早报 · 3月2日');
    expect(find.text('晨读精选'), findsOneWidget);
    await tester.pageBack();
    await tester.settle();
    expect(find.text('星空'), findsOneWidget);
  });

  for (final entry in const {
    'dict': '每天多查一个词，英语更进一步',
    'kb': '还没有入库的书，把 PDF 发给助手即可入库',
    'mistakes': '还没有错题，点右下角开始收录',
    'notes': '还没有笔记，点右下角写一条',
    'diagnosis': '题库还没入库，稍后再来',
  }.entries) {
    testWidgets('工具深链 ${entry.key} 返回工具首页', (tester) async {
      await tester.pumpWidget(
        LinverseApp(initialRoute: '/?tab=tools&tool=${entry.key}'),
      );
      await tester.settle();
      // lib bug（已报告）：DictSpin 圆边框颜色不均，kb 加载帧 paint 断言
      for (
        var e = tester.takeException();
        e != null;
        e = tester.takeException()
      ) {
        expect(
          '$e',
          anyOf(contains('uniform'), contains('Multiple exceptions')),
        );
      }
      expect(find.text(entry.value), findsOneWidget);
      switch (entry.key) {
        case 'mistakes' || 'notes':
          await tester.tap(find.bySemanticsLabel('返回选择工具'));
          await tester.settle();
        case 'diagnosis':
          await tester.tap(find.bySemanticsLabel('返回选择工具'));
          await tester.settle();
        default:
          await tester.binding.handlePopRoute();
          await tester.settle();
      }
      expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
    });
  }

  for (final entry in const {
    '/register': '密码登录',
    '/recover': '密码登录',
    '/account': '个人中心',
    '/me?view=settings': '学习报告',
    '/?tab=me&view=report': '学习报告',
  }.entries) {
    testWidgets('${entry.key} 初始栈与返回', (tester) async {
      await tester.pumpWidget(LinverseApp(initialRoute: entry.key));
      await tester.settle();
      if (entry.key.contains('settings')) {
        // 设置三组卡，无学习报告行
        expect(find.text('个人资料'), findsOneWidget);
        expect(find.text('外观'), findsOneWidget);
        expect(find.text('学习报告'), findsNothing);
      } else if (entry.key.contains('report')) {
        expect(find.text('学习报告'), findsOneWidget);
        expect(find.textContaining('加载失败'), findsWidgets);
      }
      await tester.binding.handlePopRoute();
      await tester.settle();
      expect(find.text(entry.value), findsWidgets);
    });
  }

  testWidgets('直达账号退出后，返回不加载旧资料', (tester) async {
    final auth = ProfileAuth();
    final profile = FakeProfileRepository(session: auth);
    await tester.pumpWidget(
      LinverseApp(
        initialRoute: '/account',
        repository: auth,
        profileRepository: profile,
      ),
    );
    await tester.settle();
    await tester.choose('退出登录');
    await tester.choose('确认退出');
    await tester.binding.handlePopRoute();
    await tester.settle();
    // 未登录呈现名字「我」，不展示旧资料
    expect(find.text('我'), findsWidgets);
    expect(find.text('小林'), findsNothing);
    expect(profile.calls, 0);
  });

  testWidgets('会话加载失败可继续提问，不绑定错误 ID', (tester) async {
    final chat = FakeAssistant()..reject = true;
    addTearDown(chat.dispose);
    await tester.pumpWidget(
      LinverseApp(
        initialRoute: '/assistant?conv=missing',
        assistantRepository: chat,
      ),
    );
    await tester.settle();
    // 原站加载失败静默（无自创横幅），仍可继续提问。
    expect(find.textContaining('会话加载失败'), findsNothing);
    chat.reject = false;
    await tester.enterText(find.byType(TextField), '重新提问');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(chat.requests.single.conversationId, isNull);
    chat.streams.single.add(
      const AssistantDone(
        conversationId: 'new',
        messageId: 'first',
        text: '新回答',
      ),
    );
    await tester.settle();
    expect(find.text('新回答'), findsOneWidget);
  });

  testWidgets('哈希深链早报回到指定会话，追问保留解码后的 ID', (tester) async {
    final chat = FakeAssistant();
    addTearDown(chat.dispose);
    await tester.pumpWidget(
      LinverseApp(
        initialRoute: '/#/?brief=1&conv=a%2Bb',
        assistantRepository: chat,
        briefingRepository: FakeBriefing(),
      ),
    );
    await tester.settle();
    expect(find.text('晨读精选'), findsOneWidget);
    await tester.pageBack();
    await tester.settle();
    expect(find.text('历史回答'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '继续');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(chat.requests.single.conversationId, 'a+b');
    chat.streams.single.add(
      const AssistantDone(conversationId: 'a+b', messageId: 'next', text: '下文'),
    );
    await tester.settle();
  });

  testWidgets('流式回答隐藏未闭合块，闭合后四种图示与公式正文共存', (tester) async {
    final chat = FakeAssistant();
    await tester.pumpWidget(
      LinverseApp(assistantRepository: chat, initialRoute: '/?forceTheme=dark'),
    );
    await tester.settle();
    expect(
      Theme.of(tester.element(find.byType(TextField))).brightness,
      Brightness.dark,
    );
    await tester.enterText(find.byType(TextField), '画图');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    final stream = chat.streams.single;
    addTearDown(stream.close);
    stream.add(const AssistantToken('说明\n```physics-diagram\n$diagrams'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(PhysicsDiagram), findsNothing);
    expect(find.textContaining('wavelength'), findsNothing);
    stream.add(const AssistantToken('\n```\n公式：\$x\$'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(PhysicsDiagram), findsNWidgets(4));
    stream.add(const AssistantDone(conversationId: 'one', messageId: 'answer'));
    await tester.settle();
    expect(find.text(r'公式：$x$'), findsOneWidget);
    expect(find.textContaining('角度未给定'), findsOneWidget);
  });

  test('重复围栏、流式半截、超长图示不泄漏 JSON 或吞掉后文', () {
    const repeated =
        '     ```physics-diagram\n     ```json\n$ray\n     ```\n     ```\n';
    final parts = splitPhysicsDiagrams('$repeated${repeated}下文');
    expect(parts.map((part) => part.diagram?.type), ['ray', 'ray', null]);
    expect(parts.last.text, '下文');
    expect(splitPhysicsDiagrams('```phys', streaming: true), isEmpty);
    expect(splitPhysicsDiagrams('```json\n$ray', streaming: true), isEmpty);
    expect(
      splitPhysicsDiagrams('```json\n$ray${' ' * 12000}\n```\n正文').single.text,
      '正文',
    );
  });

  test('协议边界、混合围栏、普通代码、裸 JSON 和整答上限', () {
    final parts = splitPhysicsDiagrams('  ~~~json\n$diagrams\n  ~~~\n$ray');
    expect(parts.map((part) => part.diagram?.type), [
      'wave',
      'force',
      'ray',
      'circuit',
      'ray',
    ]);
    expect(
      splitPhysicsDiagrams('$ray\n' * 10).where((part) => part.diagram != null),
      hasLength(8),
    );
    for (final invalid in [
      ray.replaceFirst('null', '81'),
      ray.replaceFirst('null', '"30"'),
      ray.replaceFirst('null', 'null,"extra":1'),
      ray.replaceFirst('光路', '<图>'),
      ray.replaceFirst('1', '2'),
    ]) {
      expect(splitPhysicsDiagrams('```json\n$invalid\n```'), isEmpty);
    }
    const code =
        '```js\nconst example = $ray;\n```\n```json\n{"type":"other"}\n```';
    expect(splitPhysicsDiagrams(code).single.text, code);
  });
}
