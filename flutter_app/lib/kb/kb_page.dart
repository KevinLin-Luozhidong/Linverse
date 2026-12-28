import 'dart:async';

import 'package:flutter/material.dart';

import '../dictionary/pack_row.dart'
    show
        DictEmpty,
        DictGlow,
        DictMiniBtn,
        DictMsgIn,
        DictSpin,
        DictToast,
        dictEase;
import '../pdf/pdf_page.dart';
import '../pdf/pdf_source.dart';
import '../theme/tokens.dart';
import 'repository.dart';

// 原站对照：frontend/src/pages/Kb.tsx + styles.css .kb-*。
// 原站没有搜索/科目分组（旧 Flutter 自创，本轮删）；书目单列分组卡，
// ≥1024 两列网格、≥1440 三列+右侧最近阅读栏（无记录整栏不渲染）。
// 封面走原站 /covers/<file>.jpg 同源路径，取不到时用原站 fallback
// （紫蓝渐变+book 图标）；Flutter 资产包未含封面图，见清单 P1。

/// Kb.tsx KB_PDF 的 file/size（书名键逐字一致）。
const _kbPdf = <String, ({String file, String size})>{
  '人教A版高中数学必修第一册': (file: 'math-b1.pdf', size: '26.1MB'),
  '人教A版高中数学必修第二册': (file: 'math-b2.pdf', size: '13.0MB'),
  '人教版高中物理必修第一册': (file: 'phys-b1.pdf', size: '16.3MB'),
  '人教版高中物理必修第二册': (file: 'phys-b2.pdf', size: '16.3MB'),
  '人教版高中物理必修第三册': (file: 'phys-b3.pdf', size: '21.6MB'),
  '人教版高中化学必修第一册': (file: 'chem-b1.pdf', size: '14.7MB'),
  '人教版高中化学必修第二册': (file: 'chem-b2.pdf', size: '20.2MB'),
  '人教版高中生物学必修1 分子与细胞': (file: 'bio-b1.pdf', size: '19.8MB'),
  '人教版高中生物学必修2 遗传与进化': (file: 'bio-b2.pdf', size: '28.8MB'),
  '人教版高中英语必修第一册': (file: 'eng-b1.pdf', size: '14.7MB'),
  '人教版高中英语必修第二册': (file: 'eng-b2.pdf', size: '14.3MB'),
  '人教版高中英语必修第三册': (file: 'eng-b3.pdf', size: '14.2MB'),
  '人教版高中语文必修上册': (file: 'chin-b-shang.pdf', size: '6.4MB'),
  '人教版高中语文必修下册': (file: 'chin-b-xia.pdf', size: '6.7MB'),
  '人教版高中语文选择性必修上册': (file: 'chin-x-shang.pdf', size: '6.0MB'),
  '人教版高中语文选择性必修中册': (file: 'chin-x-zhong.pdf', size: '7.5MB'),
  '人教版高中语文选择性必修下册': (file: 'chin-x-xia.pdf', size: '5.2MB'),
  '人教A版高中数学选择性必修第一册': (file: 'math-x1.pdf', size: '16.3MB'),
  '人教A版高中数学选择性必修第二册': (file: 'math-x2.pdf', size: '13.2MB'),
  '人教A版高中数学选择性必修第三册': (file: 'math-x3.pdf', size: '9.4MB'),
  '人教版高中英语选择性必修第一册': (file: 'eng-x1.pdf', size: '12.8MB'),
  '人教版高中英语选择性必修第二册': (file: 'eng-x2.pdf', size: '10.0MB'),
  '人教版高中英语选择性必修第三册': (file: 'eng-x3.pdf', size: '12.7MB'),
  '人教版高中英语选择性必修第四册': (file: 'eng-x4.pdf', size: '12.3MB'),
  '人教版高中物理选择性必修第一册': (file: 'phys-x1.pdf', size: '10.4MB'),
  '人教版高中物理选择性必修第二册': (file: 'phys-x2.pdf', size: '14.3MB'),
  '人教版高中物理选择性必修第三册': (file: 'phys-x3.pdf', size: '12.3MB'),
  '人教版高中化学选择性必修1 化学反应原理': (file: 'chem-x1.pdf', size: '12.3MB'),
  '人教版高中化学选择性必修2 物质结构与性质': (file: 'chem-x2.pdf', size: '10.5MB'),
  '人教版高中化学选择性必修3 有机化学基础': (file: 'chem-x3.pdf', size: '15.0MB'),
  '人教版高中生物学选择性必修1 稳态与调节': (file: 'bio-x1.pdf', size: '21.8MB'),
  '人教版高中生物学选择性必修2 生物与环境': (file: 'bio-x2.pdf', size: '28.1MB'),
  '人教版高中生物学选择性必修3 生物技术与工程': (file: 'bio-x3.pdf', size: '38.6MB'),
};

class KbPage extends StatefulWidget {
  const KbPage({
    super.key,
    required this.repository,
    required this.recentTitles,
  });

  final KbRepository repository;
  final List<String> recentTitles;

  @override
  State<KbPage> createState() => _KbPageState();
}

class _KbPageState extends State<KbPage> {
  List<KbBook>? _books;
  String _downloadingBook = '';
  String _toast = '';
  int _toastTick = 0;

  void _showToast(String message) => setState(() {
    _toast = message;
    _toastTick++;
  });

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final books = await widget.repository.books();
      if (mounted) setState(() => _books = books);
    } catch (_) {
      if (!mounted) return;
      // 原站：加载失败 toast + 空书目（页头 0 本 + 空态），无重试按钮
      setState(() => _books = const []);
      _showToast('加载失败');
    }
  }

  void _openBook(KbBook book) {
    final recent = widget.recentTitles;
    setState(() {
      recent.remove(book.title);
      recent.insert(0, book.title);
      while (recent.length > 6) {
        recent.removeLast();
      }
    });
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PdfPage(
          title: book.title,
          book: book.pdf,
          bookPage: 0,
          lastBookPage: book.pages,
        ),
      ),
    );
  }

  Future<void> _download(KbBook book) async {
    setState(() => _downloadingBook = book.title);
    DownloadResult result;
    try {
      result = await book.download?.call() ?? DownloadResult.unavailable;
    } catch (_) {
      result = DownloadResult.failed;
    }
    if (!mounted) return;
    setState(() => _downloadingBook = '');
    // 原站 downloadKbPdf：成功无提示；超限抛后端大白话；其余统一失败文案。
    // 仓库枚举分不清账号/全站超限，按账号口径（backend kbPdfProxy.js）。
    switch (result) {
      case DownloadResult.saved:
        break;
      case DownloadResult.limited:
        _showToast('今天下载的课本已经够多了（每天上限约 300MB），明天再下吧，在线查阅不受影响');
      case DownloadResult.failed || DownloadResult.unavailable:
        _showToast('原书 PDF 下载失败，请稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final books = _books;
    return Scaffold(
      backgroundColor: colors.bg,
      body: DictGlow(
        child: SafeArea(
          child: Stack(
            children: [
              if (books == null)
                // 原站 loading 时整页只有 Spin
                const Align(alignment: Alignment.topCenter, child: DictSpin())
              else
                LayoutBuilder(
                  builder: (context, bounds) {
                    final width = bounds.maxWidth;
                    final desktop = width >= Tokens.desktop;
                    final wide = width >= Tokens.wide;
                    return SingleChildScrollView(
                      // .kb-page padding 0 0 32px
                      padding: const EdgeInsets.only(bottom: 32),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: Tokens.contentWidth(width),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _header(books.length, desktop),
                              if (books.isEmpty)
                                const DictEmpty('还没有入库的书，把 PDF 发给助手即可入库')
                              else if (wide)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(child: _grid(books, 3)),
                                      if (_recentBooks(books).isNotEmpty) ...[
                                        const SizedBox(width: 16),
                                        _recentRail(books, colors),
                                      ],
                                    ],
                                  ),
                                )
                              else if (desktop)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                  child: _grid(books, 2),
                                )
                              else
                                _list(books, colors),
                              _footerTip(colors),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              DictToast(message: _toast, tick: _toastTick),
            ],
          ),
        ),
      ),
    );
  }

  List<KbBook> _recentBooks(List<KbBook> books) {
    final byTitle = {for (final book in books) book.title: book};
    return [
      for (final title in widget.recentTitles.take(6))
        if (byTitle[title] case final book?) book,
    ];
  }

  /// .kb-header：margin 14px 16px 12px、radius20、padding 16px 18px、
  /// 紫蓝渐变色带（120deg #7c3aed→#2563eb 58%→#0891b2 115%）白字；
  /// 桌面 padding 22px 24px、radius22、图标 54、标题 23、数字 34。
  Widget _header(int count, bool desktop) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      padding: desktop
          ? const EdgeInsets.symmetric(horizontal: 24, vertical: 22)
          : const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment(-.866, -.5),
          end: Alignment(.866, .5),
          colors: [Color(0xff7c3aed), Color(0xff2563eb), Color(0xff0891b2)],
          stops: [0, .58, 1],
        ),
        borderRadius: BorderRadius.circular(desktop ? 22 : 20),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(80, 70, 229, .32),
            offset: Offset(0, 12),
            blurRadius: 28,
          ),
          BoxShadow(
            color: Color.fromRGBO(255, 255, 255, .35),
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: desktop ? 54 : 46,
            height: desktop ? 54 : 46,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: .20),
              borderRadius: BorderRadius.circular(desktop ? 16 : 14),
              boxShadow: [
                BoxShadow(
                  color: Colors.white.withValues(alpha: .4),
                  offset: const Offset(0, 1),
                ),
              ],
            ),
            child: const Icon(
              Icons.storage_outlined,
              size: 22,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text(
                    '知识库',
                    style: TextStyle(
                      fontSize: desktop ? 23 : 19,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
                Text(
                  'AI「查课本」的数据来源',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: .82),
                  ),
                ),
              ],
            ),
          ),
          Column(
            children: [
              Text(
                '$count',
                style: TextStyle(
                  fontSize: desktop ? 34 : 28,
                  fontWeight: FontWeight.w800,
                  height: 1,
                  color: Colors.white,
                ),
              ),
              Text(
                '本书',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.white.withValues(alpha: .82),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 手机/平板 .kb-list：margin 0 16px、--card 底、line 边、radius18、
  /// 行间 1px 分隔线。
  Widget _list(List<KbBook> books, GlassPalette colors) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: colors.card,
        border: Border.all(color: colors.edge),
        borderRadius: BorderRadius.circular(18),
        boxShadow: [Tokens.glassShadow(colors)],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (final (index, book) in books.indexed) ...[
            if (index > 0) Divider(height: 1, color: colors.line),
            _item(book, index, desktop: false),
          ],
        ],
      ),
    );
  }

  /// 桌面 .kb-list 网格：gap14、书卡独立 --card/radius18/padding16。
  Widget _grid(List<KbBook> books, int columns) {
    return LayoutBuilder(
      builder: (context, bounds) {
        final itemWidth = (bounds.maxWidth - 14 * (columns - 1)) / columns;
        return Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            for (final (index, book) in books.indexed)
              SizedBox(
                width: itemWidth,
                height: 136, // 封面 104 + 上下 padding 16
                child: _item(book, index, desktop: true),
              ),
          ],
        );
      },
    );
  }

  /// .kb-item：flex gap10、padding 13px 14px（桌面 16）、msgIn .28s both
  /// delay i*40ms、:active blue-soft 底；整卡不可点，只有两个 mini-btn。
  Widget _item(KbBook book, int index, {required bool desktop}) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final meta = _kbPdf[book.title];
    final downloading = _downloadingBook == book.title;
    return DictMsgIn(
      delay: Duration(milliseconds: index * 40),
      duration: const Duration(milliseconds: 280),
      child: _PressBackground(
        color: colors.blue.withValues(alpha: dark ? .14 : .12),
        builder: (background) => Container(
          padding: desktop
              ? const EdgeInsets.all(16)
              : const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: desktop
              ? BoxDecoration(
                  color: background ?? colors.card,
                  border: Border.all(color: colors.line),
                  borderRadius: BorderRadius.circular(18),
                )
              : BoxDecoration(color: background),
          child: Row(
            children: [
              _cover(book, index, desktop: desktop),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Text(
                        '《${book.title}》',
                        maxLines: desktop ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          height: desktop ? 1.45 : null,
                          color: colors.ink,
                        ),
                      ),
                    ),
                    // .kb-pdf-row：flex gap8 wrap、margin-bottom 10（桌面 0）
                    Padding(
                      padding: EdgeInsets.only(bottom: desktop ? 0 : 10),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            meta == null ? '原书 PDF' : '原书 PDF · ${meta.size}',
                            style: TextStyle(fontSize: 13, color: colors.ink2),
                          ),
                          DictMiniBtn(
                            label: '在线查阅',
                            onTap: () => _openBook(book),
                          ),
                          DictMiniBtn(
                            label: downloading ? '下载中…' : '下载',
                            onTap: downloading ? null : () => _download(book),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// .kb-cover：54×76 radius8（桌面 74×104 radius10）、阴影、序号角标；
  /// fallback 紫蓝渐变 + book 图标 20。
  Widget _cover(KbBook book, int index, {required bool desktop}) {
    final meta = _kbPdf[book.title];
    final width = desktop ? 74.0 : 54.0;
    final height = desktop ? 104.0 : 76.0;
    final radius = desktop ? 10.0 : 8.0;
    final fallback = Container(
      width: width,
      height: height,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment(-.5, -1),
          end: Alignment(.5, 1),
          colors: [Color(0xff8b5cf6), Color(0xff3b82f6)],
        ),
      ),
      child: const Icon(
        Icons.menu_book_outlined,
        size: 20,
        color: Colors.white,
      ),
    );
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(15, 27, 45, .28),
            offset: Offset(0, 3),
            blurRadius: 10,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (meta == null)
            fallback
          else
            Image.asset(
              'assets/covers/${meta.file.replaceAll('.pdf', '.jpg')}',
              fit: BoxFit.cover,
              filterQuality: FilterQuality.high,
              errorBuilder: (_, _, _) => fallback,
            ),
          Positioned(
            top: 0,
            left: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: const BoxDecoration(
                color: Color.fromRGBO(15, 27, 45, .72),
                borderRadius: BorderRadius.only(
                  bottomRight: Radius.circular(8),
                ),
              ),
              child: Text(
                '${index + 1}',
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  height: 1,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// .kb-recent（≥1440）：宽 260、--card、line 边、radius18、
  /// padding 14px 10px 8px、顶部紫色渐变；条目小封面 36×51 + 书名/大小。
  Widget _recentRail(List<KbBook> books, GlassPalette colors) {
    final recent = _recentBooks(books);
    return Container(
      width: 260,
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 8),
      decoration: BoxDecoration(
        color: colors.card,
        border: Border.all(color: colors.line),
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0xff8b5cf6).withValues(alpha: .16),
            Colors.transparent,
          ],
          stops: const [0, .35],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Row(
              children: [
                Icon(Icons.schedule, size: 14, color: colors.ink2),
                const SizedBox(width: 6),
                Text(
                  '最近阅读',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: colors.ink2,
                  ),
                ),
              ],
            ),
          ),
          for (final book in recent)
            _PressBackground(
              color: colors.blue.withValues(
                alpha: Theme.of(context).brightness == Brightness.dark
                    ? .14
                    : .12,
              ),
              builder: (background) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _openBook(book),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: background,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      _recentCover(book),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '《${book.title}》',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                height: 1.4,
                                color: colors.ink,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _kbPdf[book.title] == null
                                  ? '原书 PDF'
                                  : '原书 PDF · ${_kbPdf[book.title]!.size}',
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.ink3,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _recentCover(KbBook book) {
    final meta = _kbPdf[book.title];
    final fallback = Container(
      width: 36,
      height: 51,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment(-.5, -1),
          end: Alignment(.5, 1),
          colors: [Color(0xff8b5cf6), Color(0xff3b82f6)],
        ),
      ),
      child: const Icon(
        Icons.menu_book_outlined,
        size: 16,
        color: Colors.white,
      ),
    );
    return Container(
      width: 36,
      height: 51,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(15, 27, 45, .28),
            offset: Offset(0, 2),
            blurRadius: 7,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: meta == null
          ? fallback
          : Image.asset(
              'assets/covers/${meta.file.replaceAll('.pdf', '.jpg')}',
              fit: BoxFit.cover,
              filterQuality: FilterQuality.high,
              errorBuilder: (_, _, _) => fallback,
            ),
    );
  }

  /// .kb-footer-tip：margin 14px 16px 0、padding 11px 14px、radius12、
  /// blue-soft 底、ink2 12px lh1.6、info 图标 14 blue。
  Widget _footerTip(GlassPalette colors) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: colors.blue.withValues(alpha: dark ? .14 : .12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.info_outline, size: 14, color: colors.blue),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              '想加新书？把教辅 PDF 发给助手，入库后这里自动更新',
              style: TextStyle(fontSize: 12, height: 1.6, color: colors.ink2),
            ),
          ),
        ],
      ),
    );
  }
}

/// :active / :hover 背景（.kb-item:active、.kb-recent-item:hover blue-soft，
/// transition background .15s var(--ease)）。整卡不可点，只变底色。
class _PressBackground extends StatefulWidget {
  const _PressBackground({required this.color, required this.builder});
  final Color color;
  final Widget Function(Color? background) builder;

  @override
  State<_PressBackground> createState() => _PressBackgroundState();
}

class _PressBackgroundState extends State<_PressBackground> {
  bool _active = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _active = true),
      onExit: (_) => setState(() => _active = false),
      child: Listener(
        onPointerDown: (_) => setState(() => _active = true),
        onPointerUp: (_) => setState(() => _active = false),
        onPointerCancel: (_) => setState(() => _active = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          curve: dictEase,
          color: Colors.transparent,
          child: widget.builder(_active ? widget.color : null),
        ),
      ),
    );
  }
}
