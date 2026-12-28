import '../pdf/pdf_source.dart';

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
