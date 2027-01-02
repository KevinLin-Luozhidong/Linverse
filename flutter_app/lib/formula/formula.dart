import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'parser.dart';
import 'renderer_native.dart'
    if (dart.library.js_interop) 'renderer_web.dart'
    as renderer;

class Formula extends StatelessWidget {
  const Formula(this.latex, {super.key, this.display = false});

  final String latex;
  final bool display;

  @override
  Widget build(BuildContext context) {
    final delimiter = display ? r'$$' : r'$';
    return renderer.render(latex, display, '$delimiter$latex$delimiter');
  }
}

class AnswerBody extends StatelessWidget {
  const AnswerBody(this.source, {super.key, this.style});

  final String source;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb || !hasMathDelimiter(source)) {
      return Text(source, style: style);
    }
    final blocks = <Widget>[];
    var spans = <InlineSpan>[];
    void flush() {
      if (spans.isNotEmpty) {
        blocks.add(Text.rich(TextSpan(children: spans)));
        spans = <InlineSpan>[];
      }
    }

    for (final part in parseAnswer(source)) {
      switch (part.kind) {
        case PartKind.text:
          spans.add(TextSpan(text: part.content));
        case PartKind.inline:
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Formula(part.content),
            ),
          );
        case PartKind.display:
          flush();
          blocks.add(Formula(part.content, display: true));
      }
    }
    flush();
    return DefaultTextStyle.merge(
      style: style,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: blocks,
      ),
    );
  }
}
