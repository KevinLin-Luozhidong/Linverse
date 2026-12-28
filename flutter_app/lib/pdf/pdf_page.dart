import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart' as rx;

import 'pdf_source.dart';

class PdfPage extends StatefulWidget {
  const PdfPage({
    super.key,
    required this.title,
    required this.book,
    this.initialPage = 1,
  });

  final String title;
  final PdfBook book;
  final int initialPage;

  @override
  State<PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<PdfPage> {
  Future<Uint8List>? loading;
  bool downloading = false;

  Future<void> _download() async {
    if (downloading) {
      return;
    }
    setState(() => downloading = true);
    DownloadResult result;
    try {
      result = await widget.book.download?.call() ?? DownloadResult.unavailable;
    } catch (_) {
      result = DownloadResult.failed;
    }
    if (!mounted) {
      return;
    }
    setState(() => downloading = false);
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(result.message)));
  }

  Widget _failure([Object? error]) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(error is PdfUnavailable ? 'PDF 查看服务尚未接入。' : '没能打开 PDF，请重试。'),
        TextButton(
          onPressed: () => setState(() => loading = null),
          child: const Text('重试'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        tooltip: '关闭',
        icon: const Icon(Icons.close),
        onPressed: () => Navigator.pop(context),
      ),
      title: Text(widget.title, overflow: TextOverflow.ellipsis),
      actions: [
        TextButton.icon(
          onPressed: downloading ? null : _download,
          icon: const Icon(Icons.download_outlined),
          label: Text(downloading ? '下载中…' : '下载原书'),
        ),
      ],
    ),
    body: SafeArea(
      child: FutureBuilder<Uint8List>(
        future: loading ??= Future.sync(widget.book.source.load),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return _loading;
          }
          final bytes = snapshot.data;
          if (bytes == null || bytes.isEmpty) {
            return _failure(snapshot.error);
          }
          return _Reader(
            key: ObjectKey(loading),
            bytes: bytes,
            initialPage: widget.initialPage,
            failure: _failure,
          );
        },
      ),
    ),
  );
}

const _loading = Center(
  child: CircularProgressIndicator(semanticsLabel: '正在加载 PDF'),
);

class _Reader extends StatefulWidget {
  const _Reader({
    super.key,
    required this.bytes,
    required this.initialPage,
    required this.failure,
  });
  final Uint8List bytes;
  final int initialPage;
  final Widget Function() failure;

  @override
  State<_Reader> createState() => _ReaderState();
}

class _ReaderState extends State<_Reader> {
  static int nextSourceId = 0;
  final controller = rx.PdfViewerController();
  int total = 0;
  int page = 1;

  late final viewer = rx.PdfViewer.data(
    widget.bytes,
    sourceName: 'linverse-${nextSourceId++}',
    controller: controller,
    initialPageNumber: widget.initialPage,
    params: rx.PdfViewerParams(
      loadingBannerBuilder: (_, _, _) => _loading,
      errorBannerBuilder: (_, _, _, _) => widget.failure(),
      viewerOverlayBuilder: (_, _, _) => [
        rx.PdfViewerScrollThumb(controller: controller),
      ],
      onViewerReady: (document, controller) {
        if (!mounted) {
          return;
        }
        setState(() {
          total = document.pages.length;
          page = controller.pageNumber ?? widget.initialPage.clamp(1, total);
        });
        if (widget.initialPage < 1 || widget.initialPage > total) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('引用页超出范围，已打开最近的一页。')));
        }
      },
      onPageChanged: (number) {
        if (mounted && number != null && number != page) {
          setState(() => page = number);
        }
      },
    ),
  );

  Future<void> _jump() async {
    final form = GlobalKey<FormState>();
    int? target;
    final number = await showDialog<int>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) {
            Navigator.pop(context, target);
          }
        }

        return AlertDialog(
          title: const Text('跳转到 PDF 页'),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(hintText: '1–$total'),
              validator: (value) {
                target = parsePdfPage(value ?? '', total);
                return target == null ? '请输入 1 到 $total 的整数' : null;
              },
              onFieldSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            TextButton(onPressed: submit, child: const Text('跳转')),
          ],
        );
      },
    );
    if (mounted && number != null && controller.isReady) {
      await controller.goToPage(pageNumber: number);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(child: viewer),
      if (total > 0)
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: '缩小',
              onPressed: () => controller.zoomDown(),
              icon: const Icon(Icons.remove),
            ),
            TextButton.icon(
              onPressed: _jump,
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: Text('$page / $total'),
            ),
            IconButton(
              tooltip: '放大',
              onPressed: () => controller.zoomUp(),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
    ],
  );
}
