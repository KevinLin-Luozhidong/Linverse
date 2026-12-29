import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/briefing/briefing_page.dart';
import 'package:linverse_app/briefing/repository.dart';
import 'package:linverse_app/platform/platform_adapter.dart';
import 'package:linverse_app/theme/app_theme.dart';

const issue = DailyBriefing(
  date: '2025-03-02',
  title: '晨读精选',
  sections: [
    BriefingSection('空板块', []),
    BriefingSection('科学', [
      BriefingItem(
        title: '星空',
        body: '一\n二\n三\n本月天象',
        sourceName: '天文台',
        sourceUrl: 'https://example.test/sky',
      ),
    ]),
    BriefingSection('文化', [
      BriefingItem(
        title: '读书',
        body: '新书',
        sourceName: '书店',
        sourceUrl: 'javascript:void(0)',
      ),
    ]),
  ],
);

const city = ShantouBoard(
  date: '2025-03-01',
  weekday: '周六',
  hero: (place: '汕头市', condition: '晴', tempC: 24, sub: '适合出行'),
  sun: (sunrise: '06:10', sunset: '18:10', daylight: '12小时', nightLowC: 15),
  tiles: [
    (
      label: '湿度',
      value: '76',
      unit: '%',
      badge: '',
      note: '潮湿',
      bar: 76,
      markerPct: null,
      compassDeg: null,
    ),
  ],
  life: [(name: '穿衣', level: '舒适', hot: false, bar: 50, text: '穿薄外套')],
  forecast: [
    (
      dateLabel: '3/1',
      weekday: '周六',
      today: true,
      icon: 'sun',
      condition: '晴',
      hiC: 25,
      loC: 15,
      uv: '6',
      uvLabel: '强',
      windKmh: 12,
      windDir: '东风',
      note: '注意防晒',
    ),
  ],
  trips: [
    (dayLabel: '第一天', theme: '海岛', title: '南澳游', body: '环岛', stops: ['灯塔']),
  ],
  events: [
    (
      dateLabel: '3/1',
      weekLabel: '周六',
      title: '春季展',
      badge: '免费',
      next: true,
      meta: [(key: '地点', value: '展馆', countdownTo: null)],
    ),
  ],
  advice: [(title: '交通', text: '错峰出行')],
  foot: '仅供参考',
);

class FakeBriefing implements BriefingRepository {
  FutureOr<DailyBriefing?> Function() news = () => issue;
  FutureOr<ShantouBoard?> Function() board = () => city;
  int newsCalls = 0;
  int boardCalls = 0;

  @override
  Future<DailyBriefing?> latestBriefing() async {
    newsCalls++;
    return news();
  }

  @override
  Future<ShantouBoard?> latestShantouBoard() async {
    boardCalls++;
    return board();
  }
}

class Links extends PlaceholderAdapter {
  Uri? opened;
  @override
  Future<void> openExternal(Uri uri) async => opened = uri;
}

void main() {
  testWidgets('共用横幅优先最新早报，复用请求，切换看板并返回保留草稿', (tester) async {
    final fake = FakeBriefing();
    await tester.pumpWidget(LinverseApp(briefingRepository: fake));
    await tester.pumpAndSettle();
    expect(find.byTooltip('每日早报'), findsNothing);
    expect(find.text('汕头看板 · 3月1日'), findsNothing);
    expect(find.text('星空'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '草稿');
    await tester.tap(find.text('每日早报 · 3月2日'));
    await tester.pumpAndSettle();
    expect(find.text('晨读精选'), findsOneWidget);
    expect(find.text('共 2 条'), findsOneWidget);
    expect(find.text('今日头条 · 科学'), findsOneWidget);
    await tester.tap(find.text('汕头看板'));
    await tester.pumpAndSettle();
    expect(find.text('晴 24°C'), findsOneWidget);
    expect((fake.newsCalls, fake.boardCalls), (1, 1));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('草稿'), findsOneWidget);
  });

  testWidgets('看板失败不影响筛选、全文展开收起及独立安全来源跳转', (tester) async {
    final fake = FakeBriefing()..board = () => throw Exception();
    final links = Links();
    await tester.pumpWidget(
      MaterialApp(
        home: BriefingPage(repository: fake, platform: links),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('汕头看板'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, '文化'));
    await tester.pumpAndSettle();
    expect(find.text('星空'), findsNothing);
    expect(find.text('原文 ↗'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, '科学'));
    await tester.pumpAndSettle();
    expect(find.text('今日头条 · 科学'), findsNothing);
    final body = find.text('一\n二\n三\n本月天象');
    expect(tester.widget<Text>(body).maxLines, 3);
    await tester.tap(find.text('星空'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(body).maxLines, isNull);
    await tester.tap(find.text('原文 ↗'));
    await tester.pumpAndSettle();
    expect(links.opened, Uri.parse('https://example.test/sky'));
    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(body).maxLines, 3);
  });

  testWidgets('早报未返回时看板可独立进入，迟到的早报不抢切', (tester) async {
    final pending = Completer<DailyBriefing?>();
    final fake = FakeBriefing()..news = () => pending.future;
    await tester.pumpWidget(LinverseApp(briefingRepository: fake));
    await tester.pumpAndSettle();
    expect(find.text('晴 24°C'), findsOneWidget);
    await tester.tap(find.text('汕头看板 · 3月1日'));
    await tester.pumpAndSettle();
    expect(find.text('汕头市'), findsOneWidget);
    pending.complete(issue);
    await tester.pumpAndSettle();
    expect(find.text('汕头市'), findsOneWidget);
    expect(find.text('早报'), findsOneWidget);
  });

  testWidgets('窄屏暗色看板展示实况、预报切换和出行信息', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(320, 640));
    final fake = FakeBriefing()..news = () => throw Exception();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: BriefingPage(repository: fake),
      ),
    );
    await tester.pumpAndSettle();
    // 原站太阳状态行含日光时长
    expect(find.text('日出 06:10 · 日落 18:10 · 日光时长 12小时'), findsOneWidget);
    expect(find.text('76%'), findsOneWidget);
    expect(find.text('穿薄外套'), findsOneWidget);
    final list = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.text('四日预报'), 160, scrollable: list);
    await tester.pumpAndSettle();
    expect(find.text('25° / 15°'), findsOneWidget);
    await tester.tap(find.text('紫外线'));
    await tester.pumpAndSettle();
    expect(find.text('6 强'), findsOneWidget);
    await tester.tap(find.text('风力'));
    await tester.pumpAndSettle();
    expect(find.text('12 km/h 东风'), findsOneWidget);
    for (final text in ['南澳游', '灯塔', '春季展', '地点：展馆', '错峰出行', '仅供参考']) {
      await tester.scrollUntilVisible(find.text(text), 160, scrollable: list);
    }
  });

  testWidgets('默认未接入不显示横幅，直达不伪造空态', (tester) async {
    await tester.pumpWidget(const LinverseApp());
    await tester.pumpAndSettle();
    expect(find.textContaining('每日早报'), findsNothing);
    expect(find.textContaining('汕头看板'), findsNothing);
    await tester.pumpWidget(const MaterialApp(home: BriefingPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 未接入走原站空态 + 失败 toast，不写「尚未接入」
    expect(find.text('还没有早报，每天早上 8 点左右生成新一期'), findsOneWidget);
    expect(find.textContaining('加载失败'), findsWidgets);
  });

  testWidgets('空数据不显示横幅，直达失败空态加 toast，重进恢复', (tester) async {
    final fake = FakeBriefing()..news = () => null;
    fake.board = () => null;
    await tester.pumpWidget(LinverseApp(briefingRepository: fake));
    await tester.pumpAndSettle();
    expect(find.textContaining('每日早报'), findsNothing);
    expect(find.textContaining('汕头看板'), findsNothing);
    fake.board = () => throw Exception();
    await tester.pumpWidget(MaterialApp(home: BriefingPage(repository: fake)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 原站失败 = toast + 空态，无重试按钮
    expect(find.text('还没有早报，每天早上 8 点左右生成新一期'), findsOneWidget);
    expect(find.text('看板加载失败，请稍后再试'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    fake.news = () => issue;
    fake.board = () => city;
    await tester.pumpWidget(
      MaterialApp(
        home: BriefingPage(key: UniqueKey(), repository: fake),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('星空'), findsOneWidget);
  });

  testWidgets('直达早报覆盖层保留底部导航（原站 brief-overlay 只盖聊天区）', (tester) async {
    final fake = FakeBriefing();
    await tester.pumpWidget(
      LinverseApp(
        briefingRepository: fake,
        initialRoute: '/?tab=assistant&brief=1',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('晨读精选'), findsOneWidget);
    expect(find.byKey(const ValueKey('app-tabbar')), findsOneWidget);
    expect(find.text('AI助手'), findsOneWidget);
    expect(find.text('学习工具'), findsOneWidget);
    expect(find.text('个人中心'), findsOneWidget);
  });

  testWidgets('关掉再进保留板块筛选、展开清掉（原站覆盖层不卸载）', (tester) async {
    final fake = FakeBriefing();
    await tester.pumpWidget(LinverseApp(briefingRepository: fake));
    await tester.pumpAndSettle();
    await tester.tap(find.text('每日早报 · 3月2日'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '科学'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('星空'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('每日早报 · 3月2日'));
    await tester.pumpAndSettle();
    // 筛选还停在科学（文化条目不在），展开已清（变回点开看全文）
    expect(find.text('读书'), findsNothing);
    expect(find.text('星空'), findsOneWidget);
    expect(find.text('收起'), findsNothing);
    expect(find.text('点开看全文'), findsOneWidget);
  });

  testWidgets('切到看板再切回，展开清掉、筛选保留', (tester) async {
    final fake = FakeBriefing();
    await tester.pumpWidget(MaterialApp(home: BriefingPage(repository: fake)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('星空'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
    await tester.tap(find.text('汕头看板'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('早报'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsNothing);
    expect(find.text('今日头条 · 科学'), findsOneWidget);
  });
}
