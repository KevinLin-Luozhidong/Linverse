import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart' as rx;

import '../dictionary/pack_row.dart' show DictMiniBtn, DictToast;
import '../platform/native_text_field.dart';
import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import 'pdf_source.dart';

// 原站对照：frontend/src/pages/PdfViewer.tsx + Kb/Assistant 的 .pdf-overlay
// 顶栏（× + 居中标题 + 40px 占位）+ styles.css .pdf-*。
// 连续滚动、页宽贴合容器封顶 860、页距 8、右侧快速滑动手柄 34×56、
// 底部分页器（上一页/双口径页码可点跳页/下一页）。
// 原站查看器内没有下载工具栏：下载在知识库书行；只有打开失败时
// .pdf-status 里有「下载原书 PDF」mini-btn。

class PdfPage extends StatefulWidget {
  const PdfPage({
    super.key,
    required this.title,
    required this.book,
    this.initialPage = 1,
    this.bookPage,
    this.lastBookPage,
  });

  final String title;
  final PdfBook book;

  /// 打开定位的 PDF 页码（引用卡已按偏移算好）。
  final int initialPage;

  /// 本次点开的引用书页码（<=0 为前言）；不传时按 initialPage-offset 推。
  final int? bookPage;

  /// 该书最后有印刷页码的书页；不传时尾页不设上限（原站过渡行为）。
  final int? lastBookPage;

  @override
  State<PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<PdfPage> {
  Future<PdfOpenSource>? _loading;
  bool _downloading = false;
  String? _errorOverride;
  String _toast = '';
  int _toastTick = 0;

  Future<PdfOpenSource> _open() async {
    final source = widget.book.source;
    if (source case final PdfUriSource uriSource) {
      return uriSource.openUri();
    }
    return PdfOpenSource.bytes(await source.load());
  }

  void _showToast(String message) => setState(() {
    _toast = message;
    _toastTick++;
  });

  Future<void> _download() async {
    if (_downloading) return;
    setState(() => _downloading = true);
    DownloadResult result;
    try {
      result = await widget.book.download?.call() ?? DownloadResult.unavailable;
    } catch (_) {
      result = DownloadResult.failed;
    }
    if (!mounted) return;
    setState(() => _downloading = false);
    switch (result) {
      case DownloadResult.saved:
        break;
      case DownloadResult.limited:
        _showToast('今天下载的课本已经够多了（每天上限约 300MB），明天再下吧，在线查阅不受影响');
      case DownloadResult.failed || DownloadResult.unavailable:
        // 原站 PdfViewer 下载失败：错误区文案换成这一句
        setState(() => _errorOverride = '课本打不开：下载也失败了，请稍后重试');
    }
  }

  /// .pdf-status：padding 32px 16px、居中、14px、列 gap12。
  /// （color:var(--muted) 原站未定义该变量，实际继承 ink。）
  Widget _status(GlassPalette colors, String text, {bool download = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: colors.ink),
          ),
          if (download) ...[
            const SizedBox(height: 12),
            DictMiniBtn(
              label: _downloading ? '下载中…' : '下载原书 PDF',
              onTap: _downloading ? null : _download,
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Scaffold(
      backgroundColor: colors.bg,
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                // .pdf-nav：flex gap8、padding 10px 12px、border-bottom line
                GlassBar(
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ) +
                        const EdgeInsets.only(bottom: 1),
                    child: Row(
                      children: [
                        _IconBtn(
                          colors: colors,
                          onTap: () => Navigator.pop(context),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            widget.title,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: colors.ink,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // .brief-nav-sp 40px 占位，标题真居中
                        const SizedBox(width: 40),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: FutureBuilder<PdfOpenSource>(
                    future: _loading ??= _open(),
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return Align(
                          alignment: Alignment.topCenter,
                          child: _status(colors, '正在打开课本…'),
                        );
                      }
                      final source = snapshot.data;
                      if (source == null ||
                          (source.uri == null &&
                              (source.bytes == null ||
                                  source.bytes!.isEmpty))) {
                        return Align(
                          alignment: Alignment.topCenter,
                          child: _status(
                            colors,
                            _errorOverride ?? '课本打不开：加载失败',
                            download: true,
                          ),
                        );
                      }
                      return _Reader(
                        key: ObjectKey(_loading),
                        source: source,
                        initialPage: widget.initialPage,
                        offset: widget.book.offset,
                        bookPage:
                            widget.bookPage ??
                            widget.initialPage - widget.book.offset,
                        lastBookPage: widget.lastBookPage,
                        status: (text) => Align(
                          alignment: Alignment.topCenter,
                          child: _status(
                            colors,
                            _errorOverride ?? text,
                            download: true,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
            DictToast(message: _toast, tick: _toastTick),
          ],
        ),
      ),
    );
  }
}

/// .icon-btn：40×40 圆、透明底、:active scale(.88) + blue-soft 底。
class _IconBtn extends StatefulWidget {
  const _IconBtn({required this.colors, required this.onTap});
  final GlassPalette colors;
  final VoidCallback onTap;

  @override
  State<_IconBtn> createState() => _IconBtnState();
}

class _IconBtnState extends State<_IconBtn> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Semantics(
      label: '关闭',
      button: true,
      child: PressScale(
        scale: .88,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onTapDown: (_) => setState(() => _down = true),
          onTapUp: (_) => setState(() => _down = false),
          onTapCancel: () => setState(() => _down = false),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _down
                  ? colors.blue.withValues(alpha: dark ? .14 : .12)
                  : Colors.transparent,
            ),
            child: Icon(Icons.close, size: 20, color: colors.ink),
          ),
        ),
      ),
    );
  }
}

class _Reader extends StatefulWidget {
  const _Reader({
    super.key,
    required this.source,
    required this.initialPage,
    required this.offset,
    required this.bookPage,
    required this.lastBookPage,
    required this.status,
  });
  final PdfOpenSource source;
  final int initialPage;
  final int offset;
  final int bookPage;
  final int? lastBookPage;
  final Widget Function(String text) status;

  @override
  State<_Reader> createState() => _ReaderState();
}

class _ReaderState extends State<_Reader> {
  static int _nextSourceId = 0;
  late final _sourceName = 'linverse-${_nextSourceId++}';
  final _controller = rx.PdfViewerController();
  final _jumpController = TextEditingController();
  final _jumpFocus = FocusNode();
  int _total = 0;
  int _page = 1;
  bool _editing = false;

  @override
  void dispose() {
    _jumpController.dispose();
    _jumpFocus.dispose();
    super.dispose();
  }

  /// 双口径页码（PdfViewer.tsx pageLabel 逐字照抄）。
  String get _pageLabel {
    final pdfPart = 'PDF第$_page/$_total页';
    if (_page > widget.offset) {
      final last = widget.lastBookPage;
      if (last != null && _page - widget.offset > last) return pdfPart;
      return '书页第${_page - widget.offset}页（$pdfPart）';
    }
    if (widget.bookPage <= 0 && _page == widget.initialPage) {
      return '前言（$pdfPart）';
    }
    return '书前部分（$pdfPart）';
  }

  void _goTo(int page) {
    if (!_controller.isReady || _total == 0) return;
    // 原站 scrollToPage 钳制到 1..numPages，不报错
    _controller.goToPage(pageNumber: page.clamp(1, _total));
  }

  void _closeJump() {
    blurNativeInputs('pdf');
    setState(() => _editing = false);
  }

  void _submitJump() {
    _closeJump();
    final value = int.tryParse(_jumpController.text.trim());
    if (value != null) _goTo(value);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    // .pdf-scroll 底：color-mix(in srgb, var(--blue) 9%, var(--bg))
    final scrollBg = Color.alphaBlend(
      colors.blue.withValues(alpha: .09),
      colors.bg,
    );
    final params = rx.PdfViewerParams(
      backgroundColor: scrollBg,
      // 页宽贴合容器、页距 8、无侧边距（原站 PAD_Y/GAP 均为 8，
      // pdfrx margin 四边统一，取 0 保页宽，上下留白差 8px 登记 P1）
      layoutStrategy: const rx.SequentialPagesLayout(
        spacing: 8,
        margin: 0,
        fitMode: rx.PdfFitMode.fill,
      ),
      // .pdf-page-slot shadow 0 1px 5px rgba(0,0,0,.25)
      pageDropShadow: const BoxShadow(
        color: Color.fromRGBO(0, 0, 0, .25),
        offset: Offset(0, 1),
        blurRadius: 5,
      ),
      loadingBannerBuilder: (_, _, _) => widget.status('正在打开课本…'),
      errorBannerBuilder: (_, _, _, _) => widget.status('课本打不开：加载失败'),
      viewerOverlayBuilder: (_, _, _) => [
        if (_total > 1)
          rx.PdfViewerScrollThumb(
            controller: _controller,
            thumbSize: const Size(34, 56),
            margin: 2,
            thumbBuilder: (_, size, pageNumber, _) => _Thumb(label: _pageLabel),
          ),
      ],
      onViewerReady: (document, controller) {
        if (!mounted) return;
        setState(() {
          _total = document.pages.length;
          _page =
              controller.pageNumber ??
              widget.initialPage.clamp(1, _total == 0 ? 1 : _total);
        });
      },
      onPageChanged: (number) {
        if (mounted && number != null && number != _page) {
          setState(() => _page = number);
        }
      },
    );
    final uri = widget.source.uri;
    final viewer = uri != null
        ? rx.PdfViewer.uri(
            uri,
            headers: widget.source.headers,
            preferRangeAccess: widget.source.preferRangeAccess,
            withCredentials: true,
            controller: _controller,
            initialPageNumber: widget.initialPage < 1 ? 1 : widget.initialPage,
            params: params,
          )
        : rx.PdfViewer.data(
            widget.source.bytes!,
            sourceName: _sourceName,
            controller: _controller,
            initialPageNumber: widget.initialPage < 1 ? 1 : widget.initialPage,
            params: params,
          );
    return Column(
      children: [
        Expanded(
          child: ColoredBox(
            color: scrollBg,
            child: Center(
              child: ConstrainedBox(
                // MAX_PAGE_W 860 桌面封顶居中
                constraints: const BoxConstraints(maxWidth: 860),
                child: viewer,
              ),
            ),
          ),
        ),
        if (_total > 0) _pager(colors),
      ],
    );
  }

  /// .pdf-pager：flex 居中 gap8、padding10、bg、border-top line；
  /// .pdf-pageno 14px（--muted 未定义，继承 ink）、按钮 padding 6px 4px。
  Widget _pager(GlassPalette colors) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.bg,
        border: Border(top: BorderSide(color: colors.line)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          DictMiniBtn(
            label: '上一页',
            onTap: _page <= 1 ? null : () => _goTo(_page - 1),
          ),
          const SizedBox(width: 8),
          if (_editing) ...[
            SizedBox(
              width: 72,
              child: NativeTextInput(
                group: 'pdf',
                fieldKey: 'page',
                label: '页码',
                hint: '',
                controller: _jumpController,
                focusNode: _jumpFocus,
                autofocus: !usesNativeInputs,
                keyboardType: TextInputType.number,
                inputMode: 'numeric',
                enterKeyHint: 'done',
                autocomplete: 'off',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 16, color: colors.ink),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 6,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: colors.card,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: colors.line),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: colors.line),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: colors.line),
                  ),
                ),
                onSubmitted: (_) => _submitJump(),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '/ $_total',
              style: TextStyle(fontSize: 14, color: colors.ink),
            ),
            const SizedBox(width: 8),
            DictMiniBtn(label: '跳转', onTap: _submitJump),
            const SizedBox(width: 8),
            DictMiniBtn(label: '取消', onTap: _closeJump),
          ] else
            Semantics(
              label: '点击输入页码跳转',
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () {
                  _jumpController.text = '$_page';
                  setState(() => _editing = true);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!mounted || !_editing) return;
                    if (!usesNativeInputs) _jumpFocus.requestFocus();
                    _jumpController.selection = TextSelection(
                      baseOffset: 0,
                      extentOffset: _jumpController.text.length,
                    );
                  });
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  child: Text(
                    _pageLabel,
                    style: TextStyle(fontSize: 14, color: colors.ink),
                  ),
                ),
              ),
            ),
          const SizedBox(width: 8),
          DictMiniBtn(
            label: '下一页',
            onTap: _page >= _total ? null : () => _goTo(_page + 1),
          ),
        ],
      ),
    );
  }
}

/// .pdf-thumb：34×56、radius17、rgba(28,28,32,.5)、opacity .55、
/// 拖动时 rgba(28,28,32,.82) opacity 1 + 左侧页码气泡；
/// 上下 chevron 16×26 stroke2。
class _Thumb extends StatefulWidget {
  const _Thumb({required this.label});
  final String label;

  @override
  State<_Thumb> createState() => _ThumbState();
}

class _ThumbState extends State<_Thumb> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => setState(() => _dragging = true),
      onPointerUp: (_) => setState(() => _dragging = false),
      onPointerCancel: (_) => setState(() => _dragging = false),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 34,
            height: 56,
            decoration: BoxDecoration(
              color: Color.fromRGBO(28, 28, 32, _dragging ? .82 : .5),
              borderRadius: BorderRadius.circular(17),
            ),
            child: Opacity(
              opacity: _dragging ? 1 : .55,
              child: const Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.keyboard_arrow_up, size: 16, color: Colors.white),
                  SizedBox(height: 2),
                  Icon(
                    Icons.keyboard_arrow_down,
                    size: 16,
                    color: Colors.white,
                  ),
                ],
              ),
            ),
          ),
          if (_dragging)
            Positioned(
              right: 44, // 手柄宽 34 + 气泡间隔 10
              top: 0,
              bottom: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: const Color.fromRGBO(20, 20, 24, .88),
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: const [
                      BoxShadow(
                        color: Color.fromRGBO(0, 0, 0, .3),
                        offset: Offset(0, 2),
                        blurRadius: 8,
                      ),
                    ],
                  ),
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(fontSize: 14, color: Colors.white),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
