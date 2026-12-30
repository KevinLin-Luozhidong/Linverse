import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../formula/formula.dart';
import '../formula/parser.dart';

/// 原站 richText.tsx MathText + latex.ts cleanLatex 的 Flutter 对应：
/// 展示态（错题卡题目/答案、笔记卡正文）行内数学渲染。
/// $…$、裸 \frac/\sqrt/\ce、单字符底数上标走 KaTeX（Formula）；
/// 其余普通文本跑 cleanLatex 兜底（下标、简单符号），绝不丢内容。
/// 父级行数截断（原站 line-clamp）由 [maxLines] + ellipsis 保留。

const _subs = {
  '0': '₀',
  '1': '₁',
  '2': '₂',
  '3': '₃',
  '4': '₄',
  '5': '₅',
  '6': '₆',
  '7': '₇',
  '8': '₈',
  '9': '₉',
};
const _syms = {
  'cdot': '·',
  'times': '×',
  'div': '÷',
  'pm': '±',
  'neq': '≠',
  'leq': '≤',
  'geq': '≥',
  'approx': '≈',
  'infty': '∞',
  'perp': '⊥',
  'parallel': '∥',
  'angle': '∠',
  'triangle': '△',
  'sqrt': '√',
  'alpha': 'α',
  'beta': 'β',
  'gamma': 'γ',
  'delta': 'δ',
  'theta': 'θ',
  'lambda': 'λ',
  'mu': 'μ',
  'pi': 'π',
  'sigma': 'σ',
  'phi': 'φ',
  'omega': 'ω',
};

/// latex.ts cleanLatex 逐行移植：LaTeX 标记转能直接看的文本。
String cleanLatex(String text) {
  var out = text
      .replaceAll(r'\(', '')
      .replaceAll(r'\)', '')
      .replaceAll(r'\[', '')
      .replaceAll(r'\]', '')
      // 转义大括号先占位：\{ \} 是字面花括号（集合 {a, b, c} 靠它）
      .replaceAll(r'\{', '\u0001')
      .replaceAll(r'\}', '\u0002');
  // 分数替换循环跑：嵌套分数单遍只换内层，上限 10 次防死循环
  final frac = RegExp(r'\\frac\{([^{}]+)\}\{([^{}]+)\}');
  for (var i = 0; i < 10; i++) {
    final next = out.replaceAllMapped(frac, (m) => '${m[1]}/${m[2]}');
    if (next == out) break;
    out = next;
  }
  String subDigits(String ds) => ds.split('').map((d) => _subs[d] ?? d).join();
  return out
      .replaceAllMapped(RegExp(r'\\text\{([^{}]*)\}'), (m) => m[1]!)
      .replaceAll(RegExp(r'\\(quad|qquad)\b'), ' ')
      .replaceAllMapped(RegExp(r'\\([a-zA-Z]+)'), (m) => _syms[m[1]] ?? m[1]!)
      .replaceAll(RegExp(r'\\[,;:!]'), '')
      .replaceAllMapped(
        RegExp(r'([a-zA-Z])_\{(\d+)\}'),
        (m) => '${m[1]}${subDigits(m[2]!)}',
      )
      .replaceAllMapped(
        RegExp(r'([a-zA-Z])_(\d+)'),
        (m) => '${m[1]}${subDigits(m[2]!)}',
      )
      .replaceAllMapped(RegExp(r'\{([^{}]*)\}'), (m) {
        // 字面花括号留着：集合 {9，8，7} 里有逗号/空格/竖线，
        // 不是 LaTeX 分组；只有紧凑分组才剥。{} 也是字面符号。
        final inner = m[1]!;
        return inner.isEmpty || RegExp(r'[\s，,|∈]').hasMatch(inner)
            ? '{$inner}'
            : inner;
      })
      .replaceAll('\u0001', '{')
      .replaceAll('\u0002', '}');
}

/// 从 source[start] 起读一个 {…} 组（花括号深度配对，支持嵌套）。
/// 返回组后下标；失败返回 null（richText.tsx readFractionGroup）。
int? _groupEnd(String source, int start) {
  if (start >= source.length || source[start] != '{') return null;
  var depth = 0;
  for (var i = start; i < source.length; i++) {
    if (source[i] == '{') {
      depth++;
    } else if (source[i] == '}') {
      depth--;
      if (depth == 0) return i + 1;
      if (depth < 0) return null;
    }
  }
  return null;
}

/// 普通文本段里裸 LaTeX 片段的终点：\frac{a}{b}、\sqrt{a}、\sqrtX、
/// \ce{…}、x^{…}/x^2。命中返回 (latex, end)，否则 null。
(String, int)? _bareMathAt(String source, int start) {
  for (final cmd in [r'\frac', r'\ce']) {
    if (source.startsWith(cmd, start)) {
      var end = _groupEnd(source, start + cmd.length);
      if (end == null) return null;
      if (cmd == r'\frac') {
        final second = _groupEnd(source, end);
        if (second == null) return null;
        end = second;
      }
      final latex = source.substring(start, end);
      // 分子/分母/化学式为空走回退（原站 readFraction/readCe）
      if (latex.contains('{}')) return null;
      return (latex, end);
    }
  }
  if (source.startsWith(r'\sqrt', start)) {
    final end = _groupEnd(source, start + 5);
    if (end != null) {
      final latex = source.substring(start, end);
      return latex.contains('{}') ? null : (latex, end);
    }
    // \sqrt 后直接跟单个字符（\sqrt5）也算开方；空格、反斜杠不算
    if (start + 5 < source.length) {
      final ch = source[start + 5];
      if (!RegExp(r'\s').hasMatch(ch) && ch != r'\') {
        return (source.substring(start, start + 6), start + 6);
      }
    }
    return null;
  }
  // 上标拆分：单字符底数 + ^ + 指数（x^2、A^{n+1}）
  final sup = RegExp(r'[A-Za-z0-9]\^(?:\{[^{}]*\}|[A-Za-z0-9])')
      .matchAsPrefix(source, start);
  if (sup != null) return (sup[0]!, sup.end);
  return null;
}

List<InlineSpan> _plainSpans(String plain) {
  final spans = <InlineSpan>[];
  var buf = StringBuffer();
  void flush() {
    if (buf.isNotEmpty) {
      spans.add(TextSpan(text: cleanLatex(buf.toString())));
      buf = StringBuffer();
    }
  }

  var i = 0;
  while (i < plain.length) {
    final hit = _bareMathAt(plain, i);
    if (hit != null) {
      flush();
      final (latex, end) = hit;
      spans.add(
        kIsWeb
            ? WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Formula(latex),
              )
            : TextSpan(text: cleanLatex(latex)),
      );
      i = end;
    } else {
      buf.write(plain[i]);
      i++;
    }
  }
  flush();
  return spans;
}

/// 卡片展示态行内数学文本（原站 MathText）：[prefix] 是「答案：」这类
/// 不同色的前置标签，与正文同一行截断。
class ToolsMathText extends StatelessWidget {
  const ToolsMathText(
    this.text, {
    super.key,
    this.style,
    this.maxLines = 2,
    this.prefix,
    this.prefixStyle,
  });

  final String text;
  final TextStyle? style;
  final int maxLines;
  final String? prefix;
  final TextStyle? prefixStyle;

  @override
  Widget build(BuildContext context) {
    final spans = <InlineSpan>[
      if (prefix != null) TextSpan(text: prefix, style: prefixStyle),
    ];
    for (final part in parseAnswer(text)) {
      switch (part.kind) {
        case PartKind.text:
          spans.addAll(_plainSpans(part.content));
        case PartKind.inline:
        case PartKind.display:
          // 卡片是行内截断态，display 公式也按行内渲染（原站 MathText 不分块）
          spans.add(
            kIsWeb
                ? WidgetSpan(
                    alignment: PlaceholderAlignment.middle,
                    child: Formula(part.content),
                  )
                : TextSpan(text: cleanLatex(part.content)),
          );
      }
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}
