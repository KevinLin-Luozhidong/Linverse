import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_client.dart';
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
import '../theme/glass.dart';
import '../theme/tokens.dart';
import 'catalog.dart';
import 'recent_store.dart';
import 'repository.dart';

export 'catalog.dart' show kbCoverAsset, kbPdfMeta;

// 原站对照：frontend/src/pages/Kb.tsx + styles.css .kb-*。
// 原站没有搜索/科目分组（旧 Flutter 自创，本轮删）；书目单列分组卡，
// ≥1024 两列网格、≥1440 三列+右侧最近阅读栏（无记录整栏不渲染）。
// 封面为原站 public/covers/ 同一批 33 张缩略图（240px 宽，与原站
// /covers/<file>.jpg 逐字节一致），已进 assets/covers/ 并在 pubspec
// 声明；无 PDF 书用原站 fallback（紫蓝渐变+book 图标）。

class KbPage extends StatefulWidget {
  const KbPage({
    super.key,
    required this.repository,
    required this.recentTitles,
    this.recentStore,
  });

  final KbRepository repository;
  final List<String> recentTitles;

  /// 最近阅读持久化（默认平台实现：Web localStorage 同键）；
  /// 测试可注入假存储模拟刷新。
  final KbRecentStore? recentStore;

  @override
  State<KbPage> createState() => _KbPageState();
}

class _KbPageState extends State<KbPage> {
  late final KbRecentStore _recentStore =
      widget.recentStore ?? createKbRecentStore();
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
    _restoreRecent();
    _load();
  }

  /// 原站 useState(() => loadRecent())：挂载时读 localStorage，
  /// 只留 KB_PDF 白名单内的书名、最多 6 本；本会话已打开的记录
  /// （共享列表非空）更新，不被旧存储覆盖。
  Future<void> _restoreRecent() async {
    final stored = await _recentStore.load();
    if (!mounted || widget.recentTitles.isNotEmpty) return;
    final titles = [
      for (final title in stored)
        if (kbPdfMeta.containsKey(title)) title,
    ].take(6).toList();
    if (titles.isEmpty) return;
    setState(() {
      widget.recentTitles
        ..clear()
        ..addAll(titles);
    });
  }

  Future<void> _load() async {
    try {
      final books = await widget.repository.books();
      if (mounted) setState(() => _books = books);
    } on ApiError catch (e) {
      if (!mounted) return;
      // 原站 catch 显示后端 message（api.ts get 抛 Error(message)），
      // 无 message 时才落「加载失败」；空书目+空态，无重试按钮
      setState(() => _books = const []);
      final message = e.message?.trim();
      _showToast(message != null && message.isNotEmpty ? message : '加载失败');
    } catch (_) {
      if (!mounted) return;
      setState(() => _books = const []);
      _showToast('加载失败');
    }
  }

  void _openBook(KbBook book) {
    // 原站 openBook：不在 KB_PDF 白名单直接 return（无 PDF 书无按钮，
    // 这里再兜一层）；记最近阅读（去重、新的排前、最多 6 本）并持久化
    if (!kbPdfMeta.containsKey(book.title)) return;
    final recent = widget.recentTitles;
    setState(() {
      recent.remove(book.title);
      recent.insert(0, book.title);
      while (recent.length > 6) {
        recent.removeLast();
      }
    });
    unawaited(_recentStore.save(List.of(recent)));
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
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment(-.866, -.5),
          end: Alignment(.866, .5),
          colors: [Color(0xff7c3aed), Color(0xff2563eb), Color(0xff0891b2)],
          stops: [0, .58, 1],
        ),
        borderRadius: BorderRadius.circular(desktop ? 22 : 20),
      ),
      child: GlassSurface(
        tier: GlassTier.g2,
        edgeLight: true,
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(desktop ? 22 : 20),
        padding: desktop
            ? const EdgeInsets.symmetric(horizontal: 24, vertical: 22)
            : const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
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
                    fontWeight: FontWeight.w700,
                    color: Colors.white.withValues(alpha: .82),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 手机/平板 .kb-list：margin 0 16px、--card 底、line 边、radius18、
  /// 行间 1px 分隔线。
  Widget _list(List<KbBook> books, GlassPalette colors) {
    return GlassSurface(
      tier: GlassTier.g2Pseudo,
      margin: const EdgeInsets.symmetric(horizontal: 16),
      borderRadius: BorderRadius.circular(18),
      padding: const EdgeInsets.all(1),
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
    final meta = kbPdfMeta[book.title];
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
                      // 无 PDF 书（Kb.tsx:163-165）：只有 ink3 文案、无按钮；
                      // 字号继承 body --fs 16px（原站该行无 kb-pdf-name 类）
                      child: meta == null
                          ? Text(
                              '该书暂无原书 PDF',
                              style: TextStyle(
                                fontSize: 16,
                                color: colors.ink3,
                              ),
                            )
                          : Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  '原书 PDF · ${meta.size}',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colors.ink2,
                                  ),
                                ),
                                DictMiniBtn(
                                  label: '在线查阅',
                                  onTap: () => _openBook(book),
                                ),
                                DictMiniBtn(
                                  label: downloading ? '下载中…' : '下载',
                                  onTap: downloading
                                      ? null
                                      : () => _download(book),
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
    final meta = kbPdfMeta[book.title];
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
              kbCoverAsset(book.title)!,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              cacheWidth: 160,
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
                                fontWeight: FontWeight.w700,
                                height: 1.4,
                                color: colors.ink,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              kbPdfMeta[book.title] == null
                                  ? '原书 PDF'
                                  : '原书 PDF · ${kbPdfMeta[book.title]!.size}',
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
    final meta = kbPdfMeta[book.title];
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
              kbCoverAsset(book.title)!,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              cacheWidth: 160,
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
          color: _active ? widget.color : Colors.transparent,
          child: widget.builder(null),
        ),
      ),
    );
  }
}
