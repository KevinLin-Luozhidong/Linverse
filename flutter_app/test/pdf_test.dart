import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/pdf/pdf_page.dart';
import 'package:linverse_app/pdf/pdf_source.dart';

class _Source implements PdfSource {
  int attempts = 0;
  final first = Completer<Uint8List>();

  @override
  Future<Uint8List> load() async {
    attempts++;
    if (attempts == 1) {
      return first.future;
    }
    throw PdfUnavailable();
  }
}

Widget viewer(PdfBook book) => MaterialApp(
  home: PdfPage(title: '课本', book: book),
);

void main() {
  test('书页加有符号偏移，手动输入使用 PDF 页号且不重复偏移', () {
    expect(const PdfBook(offset: -2).pdfPage(5), 3);
    expect(const PdfBook().pdfPage(5), 5);
    expect(const PdfBook(offset: 9).pdfPage(52), 61);
    expect(parsePdfPage(' 1 ', 61), 1);
    expect(parsePdfPage('61', 61), 61);
    for (final input in ['', '0', '-1', '62', '1.5', '0x10', '页']) {
      expect(parsePdfPage(input, 61), isNull);
    }
  });

  test('仅保留同源路径占位，不请求资源', () async {
    for (final url in [
      'https://example.invalid/book',
      '//example.invalid/book',
      '/\\other',
    ]) {
      expect(() => PendingPdfSource.sameOrigin(url), throwsArgumentError);
    }
    await expectLater(
      PendingPdfSource.sameOrigin('/api/book').load(),
      throwsA(isA<PdfUnavailable>()),
    );
    final bytes = Uint8List.fromList([1, 2]);
    expect(await PdfBytes(bytes).load(), same(bytes));
  });

  testWidgets('加载中原站文案，空数据失败态只有下载原书 PDF', (tester) async {
    final source = _Source();
    await tester.pumpWidget(viewer(PdfBook(source: source)));
    // 原站 .pdf-status「正在打开课本…」，无转圈组件
    expect(find.text('正在打开课本…'), findsOneWidget);
    source.first.complete(Uint8List(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('课本打不开：加载失败'), findsOneWidget);
    // 查看器内无下载工具栏/重试，只有失败态「下载原书 PDF」
    expect(find.text('下载原书 PDF'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    // 未接入下载：原站换成「下载也失败了」文案，不写尚未接入
    await tester.tap(find.text('下载原书 PDF'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('课本打不开：下载也失败了，请稍后重试'), findsOneWidget);
  });

  testWidgets('下载中禁用，超限 toast，异常换文案，成功无提示', (tester) async {
    final request = Completer<DownloadResult>();
    int calls = 0;
    await tester.pumpWidget(
      viewer(
        PdfBook(
          download: () async {
            calls++;
            if (calls == 1) {
              return request.future;
            }
            if (calls == 2) {
              throw StateError('unexpected');
            }
            return DownloadResult.saved;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 默认源未接入 -> 失败态，下载按钮在此
    expect(find.text('课本打不开：加载失败'), findsOneWidget);
    await tester.tap(find.text('下载原书 PDF'));
    await tester.pump();
    expect(find.text('下载中…'), findsOneWidget);
    // 下载中再点不重复发起
    await tester.tap(find.text('下载中…'));
    await tester.pump();
    expect(calls, 1);
    request.complete(DownloadResult.limited);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 超限文案抄后端账号口径
    expect(
      find.text('今天下载的课本已经够多了（每天上限约 300MB），明天再下吧，在线查阅不受影响'),
      findsOneWidget,
    );
    await tester.tap(find.text('下载原书 PDF'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('课本打不开：下载也失败了，请稍后重试'), findsOneWidget);
    await tester.tap(find.text('下载原书 PDF'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // 原站下载成功无提示
    expect(find.text('原书已下载。'), findsNothing);
    expect(calls, 3);
  });
}
