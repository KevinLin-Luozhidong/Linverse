import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/assistant/symbol_keyboard.dart';
import 'package:linverse_app/formula/formula.dart';
import 'package:linverse_app/formula/parser.dart';

void main() {
  test('行内与独立公式只去除定界符，不转换 LaTeX', () {
    expect(parseAnswer(r'水 $\ce{H2O}$ 与 $$\frac{1}{2}$$。'), [
      (kind: PartKind.text, content: '水 '),
      (kind: PartKind.inline, content: r'\ce{H2O}'),
      (kind: PartKind.text, content: ' 与 '),
      (kind: PartKind.display, content: r'\frac{1}{2}'),
      (kind: PartKind.text, content: '。'),
    ]);
  });

  test('反斜杠行内、块级与美元定界符混排，保留公式内容和空格', () {
    const source = r'角 \(\alpha\) 与 $x$：\[ \cos(\alpha-\beta) \]$$y$$';
    expect(parseAnswer(source), [
      (kind: PartKind.text, content: '角 '),
      (kind: PartKind.inline, content: r'\alpha'),
      (kind: PartKind.text, content: ' 与 '),
      (kind: PartKind.inline, content: 'x'),
      (kind: PartKind.text, content: '：'),
      (kind: PartKind.display, content: r' \cos(\alpha-\beta) '),
      (kind: PartKind.display, content: 'y'),
    ]);
    expect(hasMathDelimiter(r'\(x\)'), isTrue);
    expect(hasMathDelimiter(r'\[y\]'), isTrue);
    expect(hasMathDelimiter('无公式'), isFalse);
  });

  test('独立多行环境保留 begin/end，嵌套与星号环境配对', () {
    for (final env in ['aligned', 'cases', 'matrix', 'align*']) {
      final source = '\\begin{$env}\nx & = 1\\\\\ny & = 2\n\\end{$env}';
      expect(hasMathDelimiter(source), isTrue);
      expect(parseAnswer(source).single, (
        kind: PartKind.display,
        content: source,
      ));
    }
    const nested = r'\begin{matrix}a&\begin{matrix}b\end{matrix}\end{matrix}';
    expect(parseAnswer(nested).single, (
      kind: PartKind.display,
      content: nested,
    ));
  });

  test('反斜杠定界符半截、环境错配、转义和代码都不解析', () {
    for (final source in [
      r'\(x',
      r'\[x\)',
      r'\begin{aligned}x\end{cases}',
      r'\\(x\\) 和 \$5',
      r'''`\(x\)`
```tex
\[a\] \begin{matrix}b\end{matrix}
```
~~~
\(y\)
~~~''',
    ]) {
      expect(parseAnswer(source).single, (
        kind: PartKind.text,
        content: source,
      ));
    }
  });

  test('流式半截原样保留，闭合再展示', () {
    expect(parseAnswer(r'$x$$y$$$z$$'), [
      (kind: PartKind.inline, content: 'x'),
      (kind: PartKind.inline, content: 'y'),
      (kind: PartKind.display, content: 'z'),
    ]);
    for (final tail in [r'$x', r'$$x', r'$$x$', r'$$', r'$']) {
      expect(parseAnswer(r'$a$ 后' + tail).last, (
        kind: PartKind.text,
        content: ' 后$tail',
      ));
    }
    expect(parseAnswer('\$\$\nx\n\$\$').single, (
      kind: PartKind.display,
      content: '\nx\n',
    ));
  });

  test('转义美元、代码段、围栏和未闭合代码均原样保留', () {
    const prefix = r'''\$5 和 `$x$`
```dart
$$code$$
```
~~~
$y$
~~~
''';
    expect(parseAnswer(prefix + r'$a\$b$```$z$'), [
      (kind: PartKind.text, content: prefix),
      (kind: PartKind.inline, content: r'a\$b'),
      (kind: PartKind.text, content: r'```$z$'),
    ]);
  });

  test('反向选区替换、多字符光标位置、无光标追加及字素退格', () {
    const selected = TextEditingValue(
      text: '1234',
      selection: TextSelection(baseOffset: 3, extentOffset: 1),
    );
    final next = editSymbol(selected, 'sin');
    expect(next.text, '1sin4');
    expect(next.selection.baseOffset, 4);
    expect(editSymbol(selected, '').text, '14');
    const end = TextEditingValue(text: '题👩‍🔬');
    expect(editSymbol(end, 'π').text, '题👩‍🔬π');
    expect(editSymbol(end, '').text, '题');
    expect(editSymbol(TextEditingValue.empty, '').text, isEmpty);
  });

  testWidgets('非 Web 行内和块级组件回退含定界符原文', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Column(
          children: [Formula(r'\bad'), Formula(r'\frac{1}{2}', display: true)],
        ),
      ),
    );
    expect(find.text(r'$\bad$'), findsOneWidget);
    expect(find.text(r'$$\frac{1}{2}$$'), findsOneWidget);
  });
}
