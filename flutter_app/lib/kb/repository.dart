import 'dart:typed_data';

import '../api/api_client.dart';
import '../api/http_api_client.dart';
import '../pdf/pdf_source.dart';
import 'catalog.dart';
import 'file_save.dart';

class KbBook {
  const KbBook(
    this.title,
    this.subject,
    this.volume,
    this.pages,
    this.offset, {
    this.source = const PendingPdfSource(),
    this.download,
  });

  final String title;
  final String subject;
  final String volume;
  final int pages;
  final int offset;
  final PdfSource source;
  final Future<DownloadResult> Function()? download;

  PdfBook get pdf =>
      PdfBook(offset: offset, source: source, download: download);
}

abstract interface class KbRepository {
  Future<List<KbBook>> books();
}

class KbUnavailable implements Exception {}

class UnavailableKbRepository implements KbRepository {
  const UnavailableKbRepository();

  @override
  Future<List<KbBook>> books() async => throw KbUnavailable();
}


/// 原书 PDF 数据源：GET /api/kb/pdf?book=（原站 kbPdfUrl 同口径，
/// 后端代理 Supabase 私有桶，带账号头；Range 在线查阅不计下载限额，
/// 这里整本拉取供 pdfrx 打开）。
class HttpPdfSource implements PdfSource {
  HttpPdfSource(this.client, this.book);

  final HttpApiClient client;
  final String book;

  @override
  // 带 Range 查阅：后端只对 download=1/无 Range 整本计数，
  // bytes=0- 整本返回但不扣下载限额（原站 pdf.js Range 同口径）。
  Future<Uint8List> load() => client.getBytes(
    '/kb/pdf?book=${Uri.encodeQueryComponent(book)}',
    headers: const {'Range': 'bytes=0-'},
  );
}

/// 真实知识库仓储：GET /api/kb/books 拿已入库书名，与原站 KB_PDF
/// 白名单（catalog 33 本，含页数/偏移）取交集，顺序按后端返回
/// （原站 books.map 原序）。后端有、catalog 没有的书原站也不显示
/// PDF 入口，这里同样不编造页数。下载走 download=1 计限额，
/// 超限映射 DownloadResult.limited（原站后端大白话口径）。
class HttpKbRepository implements KbRepository {
  HttpKbRepository(this.client);

  final HttpApiClient client;

  @override
  Future<List<KbBook>> books() async {
    final data = await client.get('/kb/books');
    if (data is! Map || data['books'] is! List) throw KbUnavailable();
    final byTitle = {for (final book in kbCatalog) book.title: book};
    final books = <KbBook>[];
    for (final row in data['books'] as List) {
      if (row is! Map) continue;
      final meta = byTitle[row['book']];
      if (meta == null) continue;
      books.add(
        KbBook(
          meta.title,
          meta.subject,
          meta.volume,
          meta.pages,
          meta.offset,
          source: HttpPdfSource(client, meta.title),
          download: () => _download(meta.title),
        ),
      );
    }
    return books;
  }

  Future<DownloadResult> _download(String book) async {
    // 原生无保存通道时先报不可用，不发 download=1 白扣限额。
    if (!canSaveDownload) return DownloadResult.unavailable;
    final Uint8List bytes;
    try {
      bytes = await client.getBytes(
        '/kb/pdf?book=${Uri.encodeQueryComponent(book)}&download=1',
      );
    } on ApiError catch (e) {
      final message = e.message ?? '';
      if (message.contains('300') ||
          message.contains('上限') ||
          message.contains('够多')) {
        return DownloadResult.limited;
      }
      return DownloadResult.failed;
    } catch (_) {
      return DownloadResult.failed;
    }
    final saved = await saveDownloadedFile('$book.pdf', bytes);
    return saved ? DownloadResult.saved : DownloadResult.unavailable;
  }
}
