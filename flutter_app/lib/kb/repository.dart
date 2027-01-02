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

/// 按书名直构原书 PDF（查漏看教材/引用打开）：不依赖后端书单
/// 交集，白名单内书名即可打开，与原站 kbPdfUrl 按书名请求一致。
abstract interface class KbPdfBookSource {
  PdfBook? pdfBook(String title);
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
class HttpPdfSource implements PdfSource, PdfUriSource {
  HttpPdfSource(this.client, this.book);

  final HttpApiClient client;
  final String book;

  String get _path => '/kb/pdf?book=${Uri.encodeQueryComponent(book)}';

  Uri get uri => client.resolveUri(_path);

  @override
  Future<PdfOpenSource> openUri() async {
    final target = uri;
    return PdfOpenSource.uri(
      target.hasScheme ? target : Uri.base.resolveUri(target),
      headers: await client.headersForRequest(accept: 'application/pdf'),
    );
  }

  @override
  // 带 Range 查阅：后端只对 download=1/无 Range 整本计数，
  // bytes=0- 整本返回但不扣下载限额（原站 pdf.js Range 同口径）。
  Future<Uint8List> load() =>
      client.getBytes(_path, headers: const {'Range': 'bytes=0-'});
}

/// 真实知识库仓储：GET /api/kb/books 拿已入库书名，顺序按后端返回
/// （原站 books.map 原序）。在原站 KB_PDF 白名单（catalog 33 本，
/// 含页数/偏移）内的书带 PDF 源与下载；后端有、白名单没有的书
/// 原站照样列出并显示「该书暂无原书 PDF」无按钮（Kb.tsx:163-165），
/// 这里同样保留书名、不编造页数/源。下载走 download=1 计限额，
/// 超限映射 DownloadResult.limited（原站后端大白话口径）。
class HttpKbRepository implements KbRepository, KbPdfBookSource {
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
      final title = row['book'];
      if (title is! String || title.isEmpty) continue;
      final meta = byTitle[title];
      if (meta == null) {
        books.add(KbBook(title, '', '', 0, 0));
        continue;
      }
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

  @override
  PdfBook? pdfBook(String title) {
    final meta = kbCatalog.where((book) => book.title == title).firstOrNull;
    if (meta == null) return null;
    return PdfBook(
      offset: meta.offset,
      source: HttpPdfSource(client, title),
      download: () => _download(title),
    );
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
    // 原站 downloadKbPdf 的 a.download 是 KB_PDF 的 file（如 math-b1.pdf）
    final saved = await saveDownloadedFile(
      kbPdfMeta[book]?.file ?? '$book.pdf',
      bytes,
    );
    return saved ? DownloadResult.saved : DownloadResult.unavailable;
  }
}
