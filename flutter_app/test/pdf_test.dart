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

  testWidgets('加载、空数据、重试重新取源，默认下载明确未接入', (tester) async {
    final source = _Source();
    await tester.pumpWidget(viewer(PdfBook(source: source)));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    source.first.complete(Uint8List(0));
    await tester.pumpAndSettle();
    expect(find.text('没能打开 PDF，请重试。'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(source.attempts, 2);
    expect(find.text('PDF 查看服务尚未接入。'), findsOneWidget);
    await tester.tap(find.text('下载原书'));
    await tester.pumpAndSettle();
    expect(find.text('原书下载尚未接入。'), findsOneWidget);
  });

  testWidgets('下载中禁用，超限和异常可重试，只有明确保存才提示成功', (tester) async {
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
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载原书'));
    await tester.pump();
    final button = find.ancestor(
      of: find.text('下载中…'),
      matching: find.byWidgetPredicate((widget) => widget is TextButton),
    );
    expect(tester.widget<TextButton>(button).onPressed, isNull);
    request.complete(DownloadResult.limited);
    await tester.pumpAndSettle();
    expect(find.text('下载次数已用完，请稍后再试。'), findsOneWidget);
    await tester.tap(find.text('下载原书'));
    await tester.pumpAndSettle();
    expect(find.text('没能下载原书，请稍后重试。'), findsOneWidget);
    expect(find.text('原书已下载。'), findsNothing);
    await tester.tap(find.text('下载原书'));
    await tester.pumpAndSettle();
    expect(find.text('原书已下载。'), findsOneWidget);
  });
}
