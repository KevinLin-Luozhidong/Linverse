import 'dart:typed_data';

abstract interface class PdfSource {
  Future<Uint8List> load();
}

class PdfOpenSource {
  const PdfOpenSource.bytes(this.bytes)
    : uri = null,
      headers = null,
      preferRangeAccess = false;

  const PdfOpenSource.uri(
    this.uri, {
    this.headers = const {},
    this.preferRangeAccess = true,
  }) : bytes = null;

  final Uint8List? bytes;
  final Uri? uri;
  final Map<String, String>? headers;
  final bool preferRangeAccess;
}

abstract interface class PdfUriSource {
  Future<PdfOpenSource> openUri();
}

class PdfBytes implements PdfSource {
  const PdfBytes(this.bytes);
  final Uint8List bytes;

  @override
  Future<Uint8List> load() async => bytes;
}

class PendingPdfSource implements PdfSource {
  const PendingPdfSource() : url = null;

  PendingPdfSource.sameOrigin(String path) : url = Uri.parse(path) {
    final uri = url!;
    if (!path.startsWith('/') ||
        uri.hasAuthority ||
        uri.hasScheme ||
        path.contains('\\') ||
        uri.path.startsWith('//')) {
      throw ArgumentError('只支持同源路径');
    }
  }

  final Uri? url;

  @override
  Future<Uint8List> load() async => throw PdfUnavailable();
}

class PdfUnavailable implements Exception {}

enum DownloadResult {
  saved('原书已下载。'),
  limited('下载次数已用完，请稍后再试。'),
  failed('没能下载原书，请稍后重试。'),
  unavailable('原书下载尚未接入。');

  const DownloadResult(this.message);
  final String message;
}

class PdfBook {
  const PdfBook({
    this.offset = 0,
    this.source = const PendingPdfSource(),
    this.download,
  });

  final int offset;
  final PdfSource source;
  final Future<DownloadResult> Function()? download;

  int pdfPage(int bookPage) => bookPage + offset;
}

int? parsePdfPage(String input, int total) {
  final text = input.trim();
  if (!RegExp(r'^\d+$').hasMatch(text)) {
    return null;
  }
  final page = int.tryParse(text);
  return page != null && page >= 1 && page <= total ? page : null;
}
