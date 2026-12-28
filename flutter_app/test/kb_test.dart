import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/kb/catalog.dart';
import 'package:linverse_app/kb/repository.dart';
import 'package:linverse_app/pdf/pdf_page.dart';
import 'package:linverse_app/pdf/pdf_source.dart';

class FakeKb implements KbRepository {
  FakeKb([this.data = kbCatalog]);
  final List<KbBook> data;
  bool fail = false;

  @override
  Future<List<KbBook>> books() async {
    if (fail) throw StateError('load');
    return data;
  }
}

extension on WidgetTester {
  Future<void> select(String label) async {
    await tap(find.text(label).first);
    await pumpAndSettle();
  }

  Future<void> openKb(FakeKb fake, {bool desktop = false}) async {
    await binding.setSurfaceSize(Size(desktop ? 1280 : 390, 840));
    addTearDown(() => binding.setSurfaceSize(null));
    if (desktop) {
      platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(platformDispatcher.clearPlatformBrightnessTestValue);
    }
    await pumpWidget(LinverseApp(kbRepository: fake));
    await select('学习工具');
    await select('知识库');
  }

  Future<void> search(String query) async {
    await enterText(find.byType(TextField), query);
    await pumpAndSettle();
  }

  Future<void> closePdf() async {
    await tap(find.byTooltip('关闭'));
    await pumpAndSettle();
  }
}

void main() {
  testWidgets('33 本按科目分组，窄屏单栏，筛选与搜索取交集', (tester) async {
    expect(kbCatalog.map((book) => book.title).toSet(), hasLength(33));
    await tester.openKb(FakeKb());
    expect(find.text('数学 · 5 本'), findsOneWidget);
    expect(find.text('必修第一册 · 259 页'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text(kbCatalog.first.title)).dy,
      lessThan(tester.getTopLeft(find.text(kbCatalog[1].title)).dy),
    );
    await tester.select('物理');
    expect(find.text('数学 · 5 本'), findsNothing);
    expect(find.text('物理 · 6 本'), findsOneWidget);
    await tester.search(' 选择性必修第二册 ');
    expect(find.text('物理 · 1 本'), findsOneWidget);
    await tester.search('分子与细胞');
    expect(find.text('没有符合条件的书'), findsOneWidget);
    await tester.select('全部');
    expect(find.text('人教版高中生物学必修1 分子与细胞'), findsOneWidget);
  });

  testWidgets('深色桌面右栏最近阅读去重、重排、重进和再次打开', (tester) async {
    await tester.openKb(FakeKb(), desktop: true);
    final first = kbCatalog.first.title;
    final second = kbCatalog[1].title;
    expect(
      tester.getTopLeft(find.text('最近阅读')).dx,
      greaterThan(tester.getTopRight(find.byType(TextField)).dx),
    );
    expect(find.text('还没有阅读记录'), findsOneWidget);
    for (final title in [first, second]) {
      await tester.select(title);
      expect(find.text('PDF 查看服务尚未接入。'), findsOneWidget);
      expect(tester.widget<PdfPage>(find.byType(PdfPage)).book.offset, 7);
      await tester.closePdf();
    }
    expect(
      tester.getTopLeft(find.text(second).last).dy,
      lessThan(tester.getTopLeft(find.text(first).last).dy),
    );
    await tester.tap(find.text(first).last);
    await tester.pumpAndSettle();
    expect(find.byType(PdfPage), findsOneWidget);
    await tester.closePdf();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.select('知识库');
    expect(find.text(first), findsNWidgets(2));
    expect(
      tester.getTopLeft(find.text(first).last).dy,
      lessThan(tester.getTopLeft(find.text(second).last).dy),
    );
  });

  testWidgets('书卡传递 B2d 源、偏移和下载状态', (tester) async {
    final source = PendingPdfSource.sameOrigin('/api/book');
    final book = KbBook(
      '课本',
      '数学',
      '下册',
      100,
      -2,
      source: source,
      download: () async => DownloadResult.limited,
    );
    await tester.openKb(FakeKb([book]));
    await tester.select('课本');
    final pdf = tester.widget<PdfPage>(find.byType(PdfPage));
    expect(pdf.book.source, same(source));
    expect(pdf.book.offset, -2);
    expect(pdf.initialPage, 1);
    await tester.select('下载原书');
    expect(find.text(DownloadResult.limited.message), findsOneWidget);
  });

  testWidgets('读取失败可重试，成功空态与失败分开', (tester) async {
    final fake = FakeKb([])..fail = true;
    await tester.openKb(fake);
    expect(find.text('知识库加载失败'), findsOneWidget);
    expect(find.text('还没有入库的书'), findsNothing);
    fake.fail = false;
    await tester.select('重试');
    expect(find.text('还没有入库的书'), findsOneWidget);
  });
}
