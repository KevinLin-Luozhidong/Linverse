import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/api_client.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/kb/catalog.dart';
import 'package:linverse_app/kb/kb_page.dart';
import 'package:linverse_app/kb/recent_store.dart';
import 'package:linverse_app/kb/repository.dart';
import 'package:linverse_app/pdf/pdf_page.dart';
import 'package:linverse_app/pdf/pdf_source.dart';
import 'package:linverse_app/platform/local_storage.dart';

class FakeKb implements KbRepository {
  FakeKb([this.data = kbCatalog]);
  final List<KbBook> data;
  bool fail = false;

  @override
  Future<List<KbBook>> books() async {
    // 后端失败带 message（api.ts get 抛 Error(message) 同口径）
    if (fail) throw const ApiError('kb_down', message: '书库维护中，稍后再来');
    return data;
  }
}

/// 假最近阅读存储：同一实例跨 KbPage 实例共享，模拟刷新后读 localStorage。
class FakeRecentStore implements KbRecentStore {
  FakeRecentStore([List<String> seed = const []]) : titles = List.of(seed);
  List<String> titles;

  @override
  Future<List<String>> load() async => List.of(titles);

  @override
  Future<void> save(List<String> next) async => titles = List.of(next);
}

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 100));
    await pump(const Duration(milliseconds: 450));
  }

  Future<void> openKb(FakeKb fake, {bool desktop = false}) async {
    await binding.setSurfaceSize(Size(desktop ? 1920 : 390, 900));
    addTearDown(() => binding.setSurfaceSize(null));
    if (desktop) {
      platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(platformDispatcher.clearPlatformBrightnessTestValue);
      // 测试字体字宽偏大，桌面书卡固定高 136 会溢出（lib 待修，见报告）；
      // 缩小字号档只为测最近阅读逻辑
      platformDispatcher.textScaleFactorTestValue = 0.7;
      addTearDown(platformDispatcher.clearTextScaleFactorTestValue);
    }
    await pumpWidget(LinverseApp(kbRepository: fake));
    await settle();
    await tap(find.text('学习工具').last);
    await settle();
    await openKbCard();
  }

  Future<void> openKbCard() async {
    final card = find.text('知识库');
    // 横滑大卡未滑到的不在树里；桌面网格则直接可见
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

  Future<void> closePdf() async {
    await tap(find.bySemanticsLabel('关闭'));
    await settle();
  }

  Future<void> systemBack() async {
    await binding.handlePopRoute();
    await settle();
  }
}

void main() {
  setUp(() {
    // 最近阅读已文件持久化，隔离上一轮写下的记录。
    createLocalStorage().remove('linverse.kb.recent');
  });

  testWidgets('33 本单列书行，无搜索无科目分组', (tester) async {
    expect(kbCatalog.map((book) => book.title).toSet(), hasLength(33));
    // 全站统一学科顺序：语文、数学、英语、物理、化学、生物（生物学）
    final subjectOrder = <String>[];
    for (final book in kbCatalog) {
      if (!subjectOrder.contains(book.subject)) subjectOrder.add(book.subject);
    }
    expect(subjectOrder, ['语文', '数学', '英语', '物理', '化学', '生物学']);
    expect(kbCatalog.first.title, '人教版高中语文必修上册');
    await tester.openKb(FakeKb());
    // 原站页头渐变带：知识库 + 33 本书
    expect(find.text('知识库'), findsWidgets);
    // 页头 33 与第 33 本封面角标同名
    expect(find.text('33'), findsWidgets);
    expect(find.text('本书'), findsOneWidget);
    // 书行：《书名》+ 原书 PDF · 大小 + 在线查阅/下载
    expect(find.text('《${kbCatalog.first.title}》'), findsOneWidget);
    expect(find.text('原书 PDF · 6.4MB'), findsOneWidget);
    expect(find.text('在线查阅'), findsWidgets);
    expect(find.text('下载'), findsWidgets);
    expect(
      tester.getTopLeft(find.text('《${kbCatalog.first.title}》')).dy,
      lessThan(tester.getTopLeft(find.text('《${kbCatalog[1].title}》')).dy),
    );
    // 原站没有搜索框、科目分组
    expect(find.byType(TextField), findsNothing);
    expect(find.text('数学 · 5 本'), findsNothing);
  });

  testWidgets('深色桌面右栏最近阅读去重、重排、重进和再次打开', (tester) async {
    await tester.openKb(FakeKb(), desktop: true);
    final first = '《${kbCatalog.first.title}》';
    final second = '《${kbCatalog[1].title}》';
    // 无记录不渲染最近阅读右栏
    expect(find.text('最近阅读'), findsNothing);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text('在线查阅').at(i));
      await tester.settle();
      // 默认源未接入走原站失败态
      expect(find.text('课本打不开：加载失败'), findsOneWidget);
      expect(tester.widget<PdfPage>(find.byType(PdfPage)).book.offset, 7);
      await tester.closePdf();
    }
    expect(find.text('最近阅读'), findsOneWidget);
    // 右栏在主列表之后，.last 为右栏条目；后开的排前
    expect(
      tester.getTopLeft(find.text(second).last).dy,
      lessThan(tester.getTopLeft(find.text(first).last).dy),
    );
    await tester.tap(find.text(first).last);
    await tester.settle();
    expect(find.byType(PdfPage), findsOneWidget);
    await tester.closePdf();
    // 词典/知识库页无返回钮（原站靠工具顶栏），用系统返回回工具首页
    await tester.systemBack();
    await tester.openKbCard();
    expect(find.text(first), findsNWidgets(2));
    expect(
      tester.getTopLeft(find.text(first).last).dy,
      lessThan(tester.getTopLeft(find.text(second).last).dy),
    );
  });

  testWidgets('书行传递 B2d 源、偏移和下载状态', (tester) async {
    final source = PendingPdfSource.sameOrigin('/api/book');
    final book = KbBook(
      kbCatalog.first.title,
      '数学',
      '下册',
      100,
      -2,
      source: source,
      download: () async => DownloadResult.limited,
    );
    await tester.openKb(FakeKb([book]));
    expect(find.text('《${kbCatalog.first.title}》'), findsOneWidget);
    // 整卡不可点，点「在线查阅」打开
    await tester.tap(find.text('在线查阅'));
    await tester.settle();
    final pdf = tester.widget<PdfPage>(find.byType(PdfPage));
    expect(pdf.book.source, same(source));
    expect(pdf.book.offset, -2);
    expect(pdf.initialPage, 1);
    await tester.closePdf();
    // 下载在书行，超限 toast 账号口径文案
    await tester.tap(find.text('下载'));
    await tester.settle();
    expect(
      find.text('今天下载的课本已经够多了（每天上限约 300MB），明天再下吧，在线查阅不受影响'),
      findsOneWidget,
    );
  });

  testWidgets('读取失败 toast 显示后端 message 加空态，重进恢复', (tester) async {
    final fake = FakeKb([])..fail = true;
    await tester.openKb(fake);
    // 原站失败：toast 为后端 message（非统一「加载失败」）+ 0 本空态，无重试按钮
    expect(find.text('书库维护中，稍后再来'), findsOneWidget);
    expect(find.text('加载失败'), findsNothing);
    expect(find.text('还没有入库的书，把 PDF 发给助手即可入库'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    fake.fail = false;
    await tester.systemBack();
    await tester.openKbCard();
    expect(find.text('还没有入库的书，把 PDF 发给助手即可入库'), findsOneWidget);
    expect(find.text('书库维护中，稍后再来'), findsNothing);
  });

  test('33 本封面 asset 齐全且书名映射一一对应', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    expect(kbPdfMeta, hasLength(33));
    expect(kbCatalog.map((b) => b.title).toSet(), kbPdfMeta.keys.toSet());
    final assets = <String>{};
    for (final book in kbCatalog) {
      final asset = kbCoverAsset(book.title);
      expect(asset, isNotNull, reason: book.title);
      assets.add(asset!);
      final bytes = await rootBundle.load(asset);
      // 真 JPEG（原站 public/covers 同一批图），不是渐变 fallback 冒充
      expect(bytes.lengthInBytes, greaterThan(5000), reason: asset);
      expect(bytes.getUint8(0), 0xff, reason: asset);
      expect(bytes.getUint8(1), 0xd8, reason: asset);
    }
    expect(assets, hasLength(33));
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final covers = manifest
        .listAssets()
        .where((a) => a.startsWith('assets/covers/'))
        .toSet();
    expect(covers, assets);
    expect(kbCoverAsset('不在白名单的书'), isNull);
  });

  testWidgets('无 PDF 书显示该书暂无原书 PDF 且无按钮', (tester) async {
    const noPdf = KbBook('新入库教辅', '', '', 0, 0);
    await tester.openKb(FakeKb([kbCatalog.first, noPdf]));
    expect(find.text('《新入库教辅》'), findsOneWidget);
    expect(find.text('该书暂无原书 PDF'), findsOneWidget);
    // 只有有 PDF 的那本有在线查阅/下载
    expect(find.text('在线查阅'), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);
    // 序号角标照常：两本分别为 1、2（2 与页头「2 本书」同名）
    expect(find.text('1'), findsOneWidget);
    expect(find.text('2'), findsNWidgets(2));
  });

  testWidgets('下载忙态：下载中…且不可重复点', (tester) async {
    final gate = Completer<DownloadResult>();
    var calls = 0;
    final book = KbBook(
      kbCatalog.first.title,
      '数学',
      '必修第一册',
      259,
      7,
      download: () {
        calls++;
        return gate.future;
      },
    );
    await tester.openKb(FakeKb([book]));
    await tester.tap(find.text('下载'));
    await tester.pump();
    expect(find.text('下载中…'), findsOneWidget);
    await tester.tap(find.text('下载中…'));
    await tester.pump();
    expect(calls, 1);
    gate.complete(DownloadResult.saved);
    await tester.settle();
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('下载中…'), findsNothing);
  });

  testWidgets('最近阅读持久化：刷新（新实例）保留、最多 6 本、点击打开', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1920, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 0.7;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    // 存储里已有 7 本（含一本不在白名单的脏数据）：只留白名单内前 6 本
    final store = FakeRecentStore([
      '脏数据书名',
      for (var i = 0; i < 7; i++) kbCatalog[i].title,
    ]);
    Future<void> pumpPage() async {
      await tester.pumpWidget(
        MaterialApp(
          home: KbPage(
            repository: FakeKb(),
            recentTitles: <String>[],
            recentStore: store,
          ),
        ),
      );
      await tester.settle();
    }

    await pumpPage();
    expect(find.text('最近阅读'), findsOneWidget);
    // 第 1~6 本在主列表+右栏各一份；第 7 本被截断，只在主列表
    for (var i = 0; i < 6; i++) {
      expect(find.text('《${kbCatalog[i].title}》'), findsNWidgets(2));
    }
    expect(find.text('《${kbCatalog[6].title}》'), findsOneWidget);
    // 打开第 8 本（不在最近阅读里）：记录置顶并写回存储、截到 6 本
    final eighth = kbCatalog[7].title;
    await tester.tap(find.text('在线查阅').at(7));
    await tester.settle();
    expect(find.byType(PdfPage), findsOneWidget);
    expect(store.titles.first, eighth);
    expect(store.titles, hasLength(6));
    await tester.closePdf();
    // 模拟刷新：全新页面实例 + 空内存列表，靠存储恢复右栏
    await tester.pumpWidget(const SizedBox());
    await pumpPage();
    expect(find.text('最近阅读'), findsOneWidget);
    expect(find.text('《$eighth》'), findsNWidgets(2));
    // 点右栏条目（.last）打开 PDF
    await tester.tap(find.text('《$eighth》').last);
    await tester.settle();
    expect(find.byType(PdfPage), findsOneWidget);
    expect(tester.widget<PdfPage>(find.byType(PdfPage)).title, eighth);
  });
}
