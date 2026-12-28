import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

@JS('window.linverseMath')
external bool _render(String latex, web.HTMLElement host, bool display);

Widget render(String latex, bool display, String original) => _MathView(
  key: ValueKey((latex, display)),
  latex: latex,
  display: display,
  original: original,
);

class _MathView extends StatefulWidget {
  const _MathView({
    required super.key,
    required this.latex,
    required this.display,
    required this.original,
  });

  final String latex;
  final bool display;
  final String original;

  @override
  State<_MathView> createState() => _MathViewState();
}

class _MathViewState extends State<_MathView> {
  web.ResizeObserver? observer;
  web.HTMLElement? content;
  Size size = const Size(32, 32);
  bool failed = false;

  void applyStyle() {
    final style = DefaultTextStyle.of(context).style;
    final fontSize = MediaQuery.textScalerOf(context)
        .scale(style.fontSize ?? 16);
    content?.style.fontSize = '${fontSize}px';
    final rgb = (style.color?.toARGB32() ?? 0) & 0xffffff;
    content?.style.color = '#${rgb.toRadixString(16).padLeft(6, '0')}';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    applyStyle();
  }

  void attach(Object element) {
    if (!mounted) {
      return;
    }
    try {
      final host = element as web.HTMLElement;
      host.style.overflowX = 'auto';
      final inner = web.HTMLDivElement();
      inner.style.cssText =
          'width:max-content;margin:auto;display:flow-root;padding:3px';
      host.appendChild(inner);
      content = inner;
      applyStyle();
      if (!_render(widget.latex, inner, widget.display)) {
        setState(() => failed = true);
        return;
      }
      observer = web.ResizeObserver(
        () {
          final next = Size(
            inner.offsetWidth.toDouble(),
            inner.offsetHeight.toDouble(),
          );
          if (mounted && !next.isEmpty && next != size) {
            setState(() => size = next);
          }
        }.toJS,
      )..observe(inner);
    } catch (_) {
      setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    observer?.disconnect();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => failed
      ? Text(widget.original)
      : SizedBox(
          width: widget.display ? double.infinity : size.width,
          height: size.height,
          child: HtmlElementView.fromTagName(
            tagName: 'div',
            onElementCreated: attach,
          ),
        );
}
