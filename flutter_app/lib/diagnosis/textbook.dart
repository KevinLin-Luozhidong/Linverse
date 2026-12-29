/// 查漏补缺「看教材第 n 页」/先修链接的教材 PDF 目录与打开请求。
///
/// 逐项对照原站：frontend/src/pages/Kb.tsx:15-49 的 KB_PDF 白名单
/// （书名键与 kb_chunks.book 逐字一致）、Diagnosis.tsx:324-335 的
/// 出现条件（页码非空且该书在 KB_PDF 里才显链接/按钮）、
/// Diagnosis.tsx:399-415 的 PDF 浮层（标题「{书名} · 第 {bookPage} 页」，
/// PDF 页码 = bookPage > 0 ? bookPage + off : 1）。
///
/// 本页不自己开 PDF：点击只把算好的 [DiagnosisTextbookRequest]
/// 交给宿主回调，宿主据此 push PDF 浮层（接线见 diagnosis_page.dart
/// 的 DiagnosisPage.onOpenTextbook 文档）。目录外的书如实无 PDF，
/// 不编造文件/偏移。
library;

/// 一本原书 PDF 的白名单条目（原站 KB_PDF 的 file/off/lastBookPage；
/// size 只在知识库书行显示，诊断页不用，不抄）。
class DiagnosisTextbook {
  const DiagnosisTextbook({
    required this.file,
    required this.offset,
    required this.lastBookPage,
  });

  /// 原书 PDF 文件名（原站 downloadKbPdf 的 file，下载命名用）。
  final String file;

  /// 书页码 → PDF 页码偏移：书第 p 页 = PDF 第 p + offset 页，
  /// 前言（p <= 0）跳 PDF 第 1 页。
  final int offset;

  /// 该书最后有印刷页码的书页（尾页后记/空白页不机械减偏移）。
  final int lastBookPage;
}

/// 原站 KB_PDF 白名单（Kb.tsx:15-49，33 本，逐本抄 file/off/
/// lastBookPage）。新书入库时与原站、后端白名单同步改。
const diagnosisTextbookCatalog = <String, DiagnosisTextbook>{
  '人教A版高中数学必修第一册': DiagnosisTextbook(
    file: 'math-b1.pdf',
    offset: 7,
    lastBookPage: 259,
  ),
  '人教A版高中数学必修第二册': DiagnosisTextbook(
    file: 'math-b2.pdf',
    offset: 7,
    lastBookPage: 270,
  ),
  '人教版高中物理必修第一册': DiagnosisTextbook(
    file: 'phys-b1.pdf',
    offset: 5,
    lastBookPage: 127,
  ),
  '人教版高中物理必修第二册': DiagnosisTextbook(
    file: 'phys-b2.pdf',
    offset: 5,
    lastBookPage: 107,
  ),
  '人教版高中物理必修第三册': DiagnosisTextbook(
    file: 'phys-b3.pdf',
    offset: 5,
    lastBookPage: 137,
  ),
  '人教版高中化学必修第一册': DiagnosisTextbook(
    file: 'chem-b1.pdf',
    offset: 5,
    lastBookPage: 129,
  ),
  '人教版高中化学必修第二册': DiagnosisTextbook(
    file: 'chem-b2.pdf',
    offset: 5,
    lastBookPage: 129,
  ),
  '人教版高中生物学必修1 分子与细胞': DiagnosisTextbook(
    file: 'bio-b1.pdf',
    offset: 9,
    lastBookPage: 131,
  ),
  '人教版高中生物学必修2 遗传与进化': DiagnosisTextbook(
    file: 'bio-b2.pdf',
    offset: 9,
    lastBookPage: 126,
  ),
  '人教版高中英语必修第一册': DiagnosisTextbook(
    file: 'eng-b1.pdf',
    offset: 7,
    lastBookPage: 126,
  ),
  '人教版高中英语必修第二册': DiagnosisTextbook(
    file: 'eng-b2.pdf',
    offset: 7,
    lastBookPage: 115,
  ),
  '人教版高中英语必修第三册': DiagnosisTextbook(
    file: 'eng-b3.pdf',
    offset: 7,
    lastBookPage: 118,
  ),
  '人教版高中语文必修上册': DiagnosisTextbook(
    file: 'chin-b-shang.pdf',
    offset: 7,
    lastBookPage: 143,
  ),
  '人教版高中语文必修下册': DiagnosisTextbook(
    file: 'chin-b-xia.pdf',
    offset: 7,
    lastBookPage: 158,
  ),
  '人教版高中语文选择性必修上册': DiagnosisTextbook(
    file: 'chin-x-shang.pdf',
    offset: 5,
    lastBookPage: 107,
  ),
  '人教版高中语文选择性必修中册': DiagnosisTextbook(
    file: 'chin-x-zhong.pdf',
    offset: 5,
    lastBookPage: 130,
  ),
  '人教版高中语文选择性必修下册': DiagnosisTextbook(
    file: 'chin-x-xia.pdf',
    offset: 5,
    lastBookPage: 114,
  ),
  '人教A版高中数学选择性必修第一册': DiagnosisTextbook(
    file: 'math-x1.pdf',
    offset: 5,
    lastBookPage: 147,
  ),
  '人教A版高中数学选择性必修第二册': DiagnosisTextbook(
    file: 'math-x2.pdf',
    offset: 5,
    lastBookPage: 105,
  ),
  '人教A版高中数学选择性必修第三册': DiagnosisTextbook(
    file: 'math-x3.pdf',
    offset: 5,
    lastBookPage: 147,
  ),
  '人教版高中英语选择性必修第一册': DiagnosisTextbook(
    file: 'eng-x1.pdf',
    offset: 7,
    lastBookPage: 120,
  ),
  '人教版高中英语选择性必修第二册': DiagnosisTextbook(
    file: 'eng-x2.pdf',
    offset: 7,
    lastBookPage: 123,
  ),
  '人教版高中英语选择性必修第三册': DiagnosisTextbook(
    file: 'eng-x3.pdf',
    offset: 7,
    lastBookPage: 120,
  ),
  '人教版高中英语选择性必修第四册': DiagnosisTextbook(
    file: 'eng-x4.pdf',
    offset: 7,
    lastBookPage: 118,
  ),
  '人教版高中物理选择性必修第一册': DiagnosisTextbook(
    file: 'phys-x1.pdf',
    offset: 5,
    lastBookPage: 121,
  ),
  '人教版高中物理选择性必修第二册': DiagnosisTextbook(
    file: 'phys-x2.pdf',
    offset: 5,
    lastBookPage: 115,
  ),
  '人教版高中物理选择性必修第三册': DiagnosisTextbook(
    file: 'phys-x3.pdf',
    offset: 5,
    lastBookPage: 136,
  ),
  '人教版高中化学选择性必修1 化学反应原理': DiagnosisTextbook(
    file: 'chem-x1.pdf',
    offset: 5,
    lastBookPage: 127,
  ),
  '人教版高中化学选择性必修2 物质结构与性质': DiagnosisTextbook(
    file: 'chem-x2.pdf',
    offset: 3,
    lastBookPage: 107,
  ),
  '人教版高中化学选择性必修3 有机化学基础': DiagnosisTextbook(
    file: 'chem-x3.pdf',
    offset: 5,
    lastBookPage: 154,
  ),
  '人教版高中生物学选择性必修1 稳态与调节': DiagnosisTextbook(
    file: 'bio-x1.pdf',
    offset: 9,
    lastBookPage: 111,
  ),
  '人教版高中生物学选择性必修2 生物与环境': DiagnosisTextbook(
    file: 'bio-x2.pdf',
    offset: 9,
    lastBookPage: 113,
  ),
  '人教版高中生物学选择性必修3 生物技术与工程': DiagnosisTextbook(
    file: 'bio-x3.pdf',
    offset: 9,
    lastBookPage: 117,
  ),
};

/// 该书有没有原书 PDF（原站 `KB_PDF[book]` 真值判断）。
bool diagnosisHasTextbookPdf(String book) =>
    diagnosisTextbookCatalog.containsKey(book);

/// 点击「看教材第 n 页」/先修链接时交给宿主的打开请求：
/// 浮层标题与 PDF 页码都已按原站口径算好，宿主原样用，
/// 不要再自己拼标题或加偏移（会重复加）。
class DiagnosisTextbookRequest {
  const DiagnosisTextbookRequest({
    required this.book,
    required this.bookPage,
    required this.textbook,
  });

  /// 书名（与 KB_PDF 键逐字一致，宿主按它取 PDF 数据源）。
  final String book;

  /// 书页码（薄弱点/先修的 page，原样保留，<= 0 为前言）。
  final int bookPage;

  /// 该书白名单条目（file/offset/lastBookPage）。
  final DiagnosisTextbook textbook;

  /// PDF 浮层标题（Diagnosis.tsx:406）：「{书名} · 第 {bookPage} 页」。
  String get overlayTitle => '$book · 第 $bookPage 页';

  /// 打开定位的 PDF 页码（Diagnosis.tsx:410）：
  /// bookPage > 0 时 bookPage + offset，前言跳第 1 页。
  int get pdfPage => bookPage > 0 ? bookPage + textbook.offset : 1;

  String get file => textbook.file;
  int get offset => textbook.offset;
  int get lastBookPage => textbook.lastBookPage;
}

/// 按原站出现条件组装打开请求：该书不在 KB_PDF 白名单时返回 null
/// （原站此时根本不渲染链接/按钮）；在白名单里才有请求。
DiagnosisTextbookRequest? diagnosisTextbookRequest(String book, int bookPage) {
  final textbook = diagnosisTextbookCatalog[book];
  if (textbook == null) return null;
  return DiagnosisTextbookRequest(
    book: book,
    bookPage: bookPage,
    textbook: textbook,
  );
}
