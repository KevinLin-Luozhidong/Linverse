import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/tokens.dart';

/// 数学符号键盘：逐组逐键照抄原站 frontend/src/MathKeyboard.tsx 的 GROUPS
/// （8 组 112 键，每组末尾 ⌫）与 frontend/src/styles.css 的 .math-* 数值。
/// 原站没有的元素不加（旧版自创的「清空」已删）；调用方接口不变：
/// 仍是 SymbolKeyboard(input: 控制器, close: 回调)，插入/退格直接改控制器，
/// 不抢焦点（原站 pointerdown preventDefault，输入框焦点与系统键盘不丢）。
class _MathKey {
  const _MathKey(
    this.label,
    this.snippet, {
    this.caret,
    this.backspace = false,
  });

  final String label; // 盘面上显示的字
  final String snippet; // 实际插入的文本
  final int? caret; // 插入后光标落在 snippet 起始后的第几位，默认末尾
  final bool backspace;
}

const _backspace = _MathKey('⌫', '', backspace: true);

const _groups = <(String, List<_MathKey>)>[
  (
    '数字',
    [
      _MathKey('1', '1'),
      _MathKey('2', '2'),
      _MathKey('3', '3'),
      _MathKey('4', '4'),
      _MathKey('5', '5'),
      _MathKey('6', '6'),
      _MathKey('7', '7'),
      _MathKey('8', '8'),
      _MathKey('9', '9'),
      _MathKey('0', '0'),
      _MathKey('.', '.'),
      _backspace,
    ],
  ),
  (
    '常用',
    [
      _MathKey('+', '+'),
      _MathKey('−', '−'),
      _MathKey('×', '×'),
      _MathKey('÷', '÷'),
      _MathKey('=', '='),
      _MathKey('±', '±'),
      _MathKey('·', '·'),
      _MathKey('%', '%'),
      _MathKey('°', '°'),
      _MathKey('(', '('),
      _MathKey(')', ')'),
      _MathKey('[', '['),
      _MathKey(']', ']'),
      _MathKey('!', '!'),
      _MathKey('∠', '∠'),
      _MathKey('，', '，'),
      _MathKey('♀', '♀'),
      _MathKey('♂', '♂'),
      _backspace,
    ],
  ),
  (
    '分数根号',
    [
      _MathKey('分数', r'\frac{}{}', caret: 6),
      _MathKey('/', '/'),
      _MathKey('√', r'\sqrt{}', caret: 6),
      _MathKey('x²', '²'),
      _MathKey('x³', '³'),
      _MathKey('xⁿ', 'x^{}', caret: 3),
      _MathKey('xₙ', 'x_{}', caret: 3),
      _MathKey('绝对值', '||', caret: 1),
      _MathKey('^', '^'),
      _MathKey('_', '_'),
      _backspace,
    ],
  ),
  (
    '函数',
    [
      _MathKey('f(x)', 'f(x)'),
      _MathKey('sin(', 'sin()', caret: 4),
      _MathKey('cos(', 'cos()', caret: 4),
      _MathKey('tan(', 'tan()', caret: 4),
      _MathKey('log(', 'log()', caret: 4),
      _MathKey('ln(', 'ln()', caret: 3),
      _MathKey('lg(', 'lg()', caret: 3),
      _MathKey('log底', r'\log_{}()', caret: 6),
      _MathKey('e', 'e'),
      _MathKey('e^x', 'e^{}', caret: 3),
      _backspace,
    ],
  ),
  (
    '希腊',
    [
      _MathKey('π', 'π'),
      _MathKey('α', 'α'),
      _MathKey('β', 'β'),
      _MathKey('γ', 'γ'),
      _MathKey('δ', 'δ'),
      _MathKey('ε', 'ε'),
      _MathKey('θ', 'θ'),
      _MathKey('λ', 'λ'),
      _MathKey('μ', 'μ'),
      _MathKey('φ', 'φ'),
      _MathKey('ω', 'ω'),
      _MathKey('Δ', 'Δ'),
      _backspace,
    ],
  ),
  (
    '集合',
    [
      _MathKey('∈', '∈'),
      _MathKey('∉', '∉'),
      _MathKey('∪', '∪'),
      _MathKey('∩', '∩'),
      _MathKey('⊂', '⊂'),
      _MathKey('⊃', '⊃'),
      _MathKey('⊆', '⊆'),
      _MathKey('⊇', '⊇'),
      _MathKey('∅', '∅'),
      _MathKey('∁', '∁'),
      _MathKey('{', '{'),
      _MathKey('}', '}'),
      _MathKey('|', '|'),
      _MathKey('ℕ', 'ℕ'),
      _MathKey('ℤ', 'ℤ'),
      _MathKey('ℚ', 'ℚ'),
      _MathKey('ℝ', 'ℝ'),
      _MathKey('ℂ', 'ℂ'),
      _backspace,
    ],
  ),
  (
    '关系',
    [
      _MathKey('<', '<'),
      _MathKey('>', '>'),
      _MathKey('≤', '≤'),
      _MathKey('≥', '≥'),
      _MathKey('≠', '≠'),
      _MathKey('≈', '≈'),
      _MathKey('∞', '∞'),
      _MathKey('∝', '∝'),
      _MathKey('⊥', '⊥'),
      _MathKey('∥', '∥'),
      _backspace,
    ],
  ),
  (
    '微积分逻辑',
    [
      _MathKey('→', '→'),
      _MathKey('∑', '∑'),
      _MathKey('∫', '∫'),
      _MathKey('∂', '∂'),
      _MathKey('∇', '∇'),
      _MathKey('∀', '∀'),
      _MathKey('∃', '∃'),
      _MathKey('∴', '∴'),
      _MathKey('∵', '∵'),
      _MathKey('向量', r'\vec{}', caret: 5),
      _MathKey('⇒', '⇒'),
      _MathKey('⇔', '⇔'),
      _MathKey('∧', '∧'),
      _MathKey('∨', '∨'),
      _MathKey('¬', '¬'),
      _backspace,
    ],
  ),
];

/// SVG 键帽（原站 symbolSvgs.ts）：19 个光学居中有问题的单字符号走
/// STIX 字形轮廓，包围盒中心定死在 viewBox (50,50) 正中；其余键走文字。
/// 键帽只负责显示，点按仍插入原 Unicode 字符（snippet 不变）。
const _symbolSvgs = <String, String>{
  '，': 'M45.9 59.6 44.9 57.7Q46.4 57.1 47.8 56.2Q49.3 55.2 50.3 53.4Q51.3 51.6 51.3 48.5Q50 49 48.9 49Q46.7 49 45.7 47.8Q44.7 46.5 44.7 44.9Q44.7 43 45.9 41.7Q47.1 40.4 49.4 40.4Q52.3 40.4 53.8 42.2Q55.3 44 55.3 47.1Q55.3 50.3 54.3 52.5Q53.2 54.7 51.7 56Q50.2 57.4 48.6 58.2Q47 59.1 45.9 59.6Z',
  '.': 'M54.6 50.2Q54.6 52 53.4 53.3Q52.2 54.6 49.9 54.6Q47.6 54.6 46.5 53.3Q45.4 52.1 45.4 50.2Q45.4 48.2 46.6 46.8Q47.8 45.4 50 45.4Q52.2 45.4 53.4 46.8Q54.6 48.3 54.6 50.2Z',
  '_': 'M69.5 51.9H30.5V48.1H69.5Z',
  '·': 'M54.5 50.2Q54.5 51.9 53.3 53.2Q52.1 54.5 49.9 54.5Q47.7 54.5 46.6 53.3Q45.5 52 45.5 50.1Q45.5 48.2 46.7 46.8Q47.9 45.5 50 45.5Q52.2 45.5 53.3 46.9Q54.5 48.3 54.5 50.2Z',
  '%': 'M68.2 23.9 37.5 76.1H33.8L60.9 30.3H60.6Q58.7 31.6 56.9 32.1Q55.1 32.7 52.7 32.7Q51.4 32.7 50.3 32.5Q49.3 32.3 47.6 31.5L47.4 31.6Q47.6 32.5 47.8 33.5Q47.9 34.6 47.9 35.9Q47.9 40.1 46.3 43.6Q44.7 47.1 41.8 49.1Q39 51.2 35.3 51.2Q31.5 51.2 29.3 48.6Q27.1 46.1 27.1 41.3Q27.1 37 28.8 33.5Q30.5 30.1 33.4 28.1Q36.2 26.1 39.7 26.1Q41.9 26.1 43.5 26.8Q45.1 27.5 46.4 28.4Q47.8 29.3 49.5 30Q51.2 30.7 53.7 30.7Q55.5 30.7 57 30.1Q58.4 29.6 60.3 28.1Q62.1 26.6 64.8 23.9ZM72.9 60.7Q72.9 64.9 71.2 68.4Q69.6 71.9 66.8 74Q64 76 60.3 76Q56.5 76 54.3 73.5Q52.1 70.9 52.1 66.1Q52.1 61.7 53.7 58.3Q55.3 54.9 58.2 52.9Q61.1 50.9 64.7 50.9Q68.7 50.9 70.8 53.5Q72.9 56 72.9 60.7ZM70.3 60.1Q70.3 53 65.6 53Q63.2 53 61.4 54.8Q59.5 56.6 58.4 59.7Q57.3 62.7 57.3 66.6Q57.3 70.2 58.3 71.8Q59.3 73.5 61.5 73.5Q63.9 73.5 65.9 71.7Q67.9 69.9 69.1 66.8Q70.3 63.7 70.3 60.1ZM45.4 35.3Q45.4 28.1 40.7 28.1Q38.3 28.1 36.4 29.9Q34.6 31.7 33.5 34.8Q32.4 37.9 32.4 41.8Q32.4 45.3 33.4 47Q34.4 48.7 36.5 48.7Q39 48.7 41 46.8Q42.9 45 44.1 41.9Q45.4 38.9 45.4 35.3Z',
  '!': 'M48.6 62.2 46.2 34.2Q46.2 32.6 46 31.4Q45.9 30.2 45.9 29.3Q45.9 27.2 46.8 25.7Q47.6 24.3 50 24.3Q52.2 24.3 53.1 25.7Q54 27.2 54 29.4Q54 31.6 53.8 34.2L51.3 62.2ZM54.5 71.4Q54.5 73.1 53.3 74.4Q52.2 75.7 50 75.7Q47.8 75.7 46.6 74.5Q45.5 73.2 45.5 71.3Q45.5 69.4 46.7 68Q47.8 66.7 50 66.7Q52.2 66.7 53.3 68.1Q54.5 69.5 54.5 71.4Z',
  '∠': 'M74.1 71.3H25.9L68.4 28.7L72.3 32L38.3 66.2H74.1Z',
  '°': 'M61.6 50Q61.6 55.4 58.3 58.5Q55.1 61.6 50 61.6Q44.9 61.6 41.6 58.5Q38.4 55.4 38.4 50Q38.4 44.6 41.7 41.5Q45 38.4 50 38.4Q53.1 38.4 55.7 39.8Q58.4 41.2 60 43.8Q61.6 46.4 61.6 50ZM57.4 50Q57.4 46.2 55.3 44.1Q53.2 42 50 42Q46.9 42 44.8 44.1Q42.6 46.2 42.6 50Q42.6 53.8 44.7 55.9Q46.8 58 50 58Q53.2 58 55.3 56Q57.4 53.9 57.4 50Z',
  '^': 'M65.8 63.8H61.3L50 40.8H49.8L38.6 63.8H34.2L47.8 36.2H52.1Z',
  '∪': 'M70.4 27.9V51.6Q70.4 57.7 67.7 62.4Q65 67 60.4 69.5Q55.8 72.1 50 72.1Q44.2 72.1 39.6 69.5Q35 66.9 32.3 62.2Q29.6 57.6 29.6 51.3V27.9H34.7V51.3Q34.7 56.8 36.8 60.3Q38.9 63.9 42.4 65.6Q45.9 67.3 50 67.3Q54.3 67.3 57.7 65.5Q61.2 63.8 63.2 60.3Q65.3 56.7 65.3 51.3V27.9Z',
  '∩': 'M70.4 72.1H65.3V48.7Q65.3 43.2 63.2 39.7Q61.1 36.1 57.6 34.4Q54.2 32.7 50 32.7Q45.8 32.7 42.3 34.4Q38.8 36.1 36.8 39.7Q34.7 43.3 34.7 48.7V72.1H29.6V48.4Q29.6 42.2 32.3 37.6Q35 33 39.6 30.5Q44.2 27.9 50 27.9Q55.8 27.9 60.4 30.5Q65 33.1 67.7 37.8Q70.4 42.4 70.4 48.7Z',
  '∨': 'M71.7 28 50.5 72H49.7L28.3 28H33.8L50.1 61.7L66.2 28Z',
  '∧': 'M71.7 72H66.2L49.9 38.4L33.8 72H28.3L49.5 28H50.3Z',
  '∇': 'M73.5 23.7 51.1 76.3H49.5L26.5 23.7ZM68.6 26.9H36.1L52.2 65.4Z',
  '∂': 'M50 40.5Q53.5 40.5 56 41.9Q58.6 43.4 60.5 46L60.9 45.9Q60.8 41.1 59.4 37Q58.1 32.9 55.4 30.5Q52.7 28 48.3 28Q46.5 28 44.5 28.5Q42.4 29 40.6 30.1L39.2 28.8Q41.4 26 44.2 24.3Q47.1 22.5 50.4 22.5Q56.7 22.5 60.6 29.4Q64.6 36.2 64.6 50.2Q64.6 63 60.9 70.2Q57.3 77.5 50 77.5Q46.5 77.5 43.1 75.5Q39.7 73.6 37.6 69.6Q35.4 65.6 35.4 59.5Q35.4 54.1 37.2 49.8Q38.9 45.6 42.1 43Q45.4 40.5 50 40.5ZM50 47Q46.4 47 44 48.7Q41.5 50.4 40.3 53.2Q39 55.9 39 59.2Q39 62.8 40.5 65.5Q42.1 68.2 44.6 69.7Q47.1 71.2 50 71.2Q54.7 71.2 57.4 67.8Q60.1 64.5 60.1 58.9Q60.1 53.8 57.5 50.4Q55 47 50 47Z',
  '∀': 'M71.6 24.2 52.5 75.8H47.5L28.4 24.2H33.9L39.6 39.7H60.4L66.1 24.2ZM58.6 44.5H41.4L50 67.8Z',
  '⊥': 'M72.9 75.8H27.1V70.7H47.3V24.2H52.7V70.7H72.9Z',
  '♀': 'M47.5 64.7V56.6Q43 56 39.4 53.4Q35.8 50.8 33.7 46.8Q31.6 42.9 31.6 38.3Q31.6 33.2 34.1 29Q36.6 24.9 40.8 22.4Q45 19.9 50.1 19.9Q55.1 19.9 59.3 22.4Q63.5 24.9 66 29Q68.4 33.2 68.4 38.3Q68.4 42.9 66.3 46.8Q64.2 50.8 60.7 53.3Q57.2 55.9 52.7 56.6V64.7H63.3V69.8H52.7V80.1H47.5V69.8H36.7V64.7ZM63.3 38.3Q63.3 34.6 61.5 31.6Q59.7 28.6 56.7 26.9Q53.8 25.1 50.1 25.1Q46.4 25.1 43.4 26.9Q40.3 28.7 38.5 31.6Q36.7 34.6 36.7 38.3Q36.7 42 38.5 45Q40.3 48.1 43.4 49.8Q46.4 51.6 50.1 51.6Q53.7 51.6 56.7 49.8Q59.7 48.1 61.5 45Q63.3 42 63.3 38.3Z',
  '♂': 'M72 38.6 71 41Q68.8 38.6 66.9 35.9Q64.9 33.2 63.3 30.4L56.6 46Q60.3 48.5 62.5 52.5Q64.7 56.6 64.7 61.3Q64.7 66.4 62.3 70.6Q59.8 74.8 55.7 77.3Q51.5 79.8 46.5 79.8Q41.4 79.8 37.2 77.3Q33 74.8 30.5 70.6Q28 66.4 28 61.3Q28 56.3 30.5 52.1Q33 47.9 37.2 45.4Q41.4 43 46.5 43Q48 43 49.5 43.2Q51 43.4 52.4 44L59 28.5Q55.8 29.4 52.5 29.7Q49.2 30 46 30.1L47 27.8Q49.7 27.1 52.9 26.1Q56.1 25.1 59 23.7Q61.9 22.2 64 20.2L65.7 20.9Q65.7 23.8 66.7 27Q67.6 30.1 69.1 33.1Q70.6 36.1 72 38.6ZM59.7 61.3Q59.7 57.6 57.9 54.7Q56.1 51.7 53.1 49.9Q50.2 48.1 46.5 48.1Q42.8 48.1 39.7 49.9Q36.7 51.7 34.9 54.7Q33.1 57.6 33.1 61.3Q33.1 65 34.9 68Q36.7 71.1 39.7 72.9Q42.8 74.7 46.5 74.7Q50.1 74.7 53.1 72.9Q56.1 71.1 57.9 68Q59.7 65 59.7 61.3Z',
};

/// 把 [symbol] 插到光标处（有选区则替换选区）；[symbol] 为空即退格
/// （删选区或光标前一个字素）。[caret] 为插入后光标在 snippet 内的
/// 偏移（如 \frac{}{} 的 caret: 6 落在分子花括号里），不填落末尾——
/// 这是给原站模板键的最小兼容扩展，旧调用 editSymbol(value, symbol) 不变。
/// 无有效光标（输入框没聚焦过）时追加到末尾，对应原站 caretRange 兜底。
TextEditingValue editSymbol(
  TextEditingValue value,
  String symbol, {
  int? caret,
}) {
  final text = value.text;
  final selection = value.selection;
  final valid = selection.isValid && selection.end <= text.length;
  final end = valid ? selection.end : text.length;
  var start = valid ? selection.start : end;
  if (symbol.isEmpty && start == end && start > 0) {
    start -= text.substring(0, start).characters.last.length;
  }
  final offset = (caret ?? symbol.length).clamp(0, symbol.length);
  return TextEditingValue(
    text: text.replaceRange(start, end, symbol),
    selection: TextSelection.collapsed(offset: start + offset),
  );
}

class SymbolKeyboard extends StatefulWidget {
  const SymbolKeyboard({
    super.key,
    required this.input,
    required this.close,
    this.isNativeFocused,
  });

  final TextEditingController input;
  final VoidCallback close;
  final ValueGetter<bool>? isNativeFocused;

  @override
  State<SymbolKeyboard> createState() => _SymbolKeyboardState();
}

class _SymbolKeyboardState extends State<SymbolKeyboard> {
  int tab = 0;

  void _handleKey(_MathKey key) {
    var value = widget.input.value;
    // 原站 caretRange：输入框没聚焦且光标在开头（0,0）时按追加到末尾处理
    // （没点过输入框就先点符号，不该插到开头）；已聚焦、光标就在开头时
    // 照原样插在开头。聚焦与否认准本控制器的 EditableText，别认错别的框。
    final selection = value.selection;
    if (selection.isValid &&
        selection.start == 0 &&
        selection.end == 0 &&
        value.text.isNotEmpty &&
        !_inputFocused()) {
      value = value.copyWith(
        selection: TextSelection.collapsed(offset: value.text.length),
      );
    }
    widget.input.value = key.backspace
        ? editSymbol(value, '')
        : editSymbol(value, key.snippet, caret: key.caret);
  }

  bool _inputFocused() {
    if (widget.isNativeFocused?.call() == true) return true;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    final editable = focusContext
        ?.findAncestorWidgetOfExactType<EditableText>();
    return editable != null && identical(editable.controller, widget.input);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    // --fss 字号档：键面字号/SVG 键帽乘它（Text 走 MediaQuery 自动缩放，
    // 行高与 SVG 尺寸是固定数值，须手动跟），padding/border 不乘。
    final textScaler = MediaQuery.textScalerOf(context);
    final keys = _groups[tab].$2;
    // .math-panel：border 1 line、radius 16、bg card、padding 10/10/12、
    // shadow 0 8px 24px rgba(0,0,0,.08)
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
      decoration: BoxDecoration(
        color: colors.card,
        border: Border.all(color: colors.line),
        borderRadius: BorderRadius.circular(Tokens.radius),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(0, 0, 0, .08),
            offset: Offset(0, 8),
            blurRadius: 24,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // .math-head：flex 居中、gap 6、margin-bottom 8
          Row(
            children: [
              Expanded(
                // .math-tabs：gap 4、横向滚动、无滚动条、不换行
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < _groups.length; i++) ...[
                        if (i > 0) const SizedBox(width: 4),
                        _MathTab(
                          name: _groups[i].$1,
                          on: tab == i,
                          colors: colors,
                          onTap: () => setState(() => tab = i),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              // .math-close：×、20px、padding 2/10、ink3，aria「收起符号盘」
              Semantics(
                button: true,
                label: '收起符号盘',
                onTap: widget.close,
                child: ExcludeSemantics(
                  child: _EnterSpaceActivatable(
                    onActivate: widget.close,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.close,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 2,
                        ),
                        child: Text(
                          '×',
                          // .math-close 字号 20px 没乘 --fss，字号档不放大它
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(fontSize: 20, color: colors.ink3),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // .math-grid：6 列、gap 6；行高按原站盒模型逐行算（见 _rowHeight）
          for (var r = 0; r * 6 < keys.length; r++) ...[
            if (r > 0) const SizedBox(height: 6),
            SizedBox(
              height: _rowHeight(keys, r, textScaler),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var c = 0; c < 6; c++) ...[
                    if (c > 0) const SizedBox(width: 6),
                    Expanded(
                      child: r * 6 + c < keys.length
                          ? _MathKeyButton(
                              key: ValueKey(
                                'math-key-${keys[r * 6 + c].label}',
                              ),
                              mathKey: keys[r * 6 + c],
                              colors: colors,
                              textScaler: textScaler,
                              onPressed: () => _handleKey(keys[r * 6 + c]),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 原站 .math-key 高度 = 内容高 + padding 9×2 + border 1×2；
  /// 内容高：SVG 键帽 26、普通键 17（line-height 1）、
  /// 超过 2 字的键 13（.math-key--sm），三者都乘 --fss（textScaler），
  /// padding/border 的 20 不乘。整行取最高键，其余拉伸对齐，
  /// 与 CSS grid 同高行一致（如函数组首行全是 sm 键，标准档行高 33）。
  double _rowHeight(List<_MathKey> keys, int row, TextScaler textScaler) {
    var content = 0.0;
    for (var c = 0; c < 6 && row * 6 + c < keys.length; c++) {
      final key = keys[row * 6 + c];
      final h = textScaler.scale(
        _symbolSvgs.containsKey(key.label)
            ? 26.0
            : key.label.length > 2
            ? 13.0
            : 17.0,
      );
      if (h > content) content = h;
    }
    return content + 20;
  }
}

/// .math-tabs button：透明底、ink3、13px、padding 6/10、圆角 999；
/// .on：blue-soft 底 + blue-deep 字 + 600。
class _MathTab extends StatelessWidget {
  const _MathTab({
    required this.name,
    required this.on,
    required this.colors,
    required this.onTap,
  });

  final String name;
  final bool on;
  final GlassPalette colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: on,
      label: name,
      onTap: onTap,
      child: ExcludeSemantics(
        child: _EnterSpaceActivatable(
          onActivate: onTap,
          child: GestureDetector(
            key: ValueKey('math-tab-$name'),
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: on ? colors.blueSoft : Colors.transparent,
                borderRadius: BorderRadius.circular(Tokens.radiusPill),
              ),
              child: Text(
                name,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: on ? FontWeight.w600 : FontWeight.normal,
                  color: on ? colors.blueDeep : colors.ink3,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// .math-key：border 1 line、bg 底、ink 字、radius 12、17px（sm 13px）、
/// line-height 1；:active scale(.92) + blue-soft 底，
/// transition transform .12s / background .2s，缓动 --ease。
/// 原站在 pointerdown 就插入（不等 click、不抢焦点），这里 onTapDown 同理。
class _MathKeyButton extends StatefulWidget {
  const _MathKeyButton({
    super.key,
    required this.mathKey,
    required this.colors,
    required this.textScaler,
    required this.onPressed,
  });

  final _MathKey mathKey;
  final GlassPalette colors;
  final TextScaler textScaler;
  final VoidCallback onPressed;

  @override
  State<_MathKeyButton> createState() => _MathKeyButtonState();
}

class _MathKeyButtonState extends State<_MathKeyButton> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final key = widget.mathKey;
    final colors = widget.colors;
    final svg = _symbolSvgs[key.label];
    return Semantics(
      button: true,
      // ⌫ 读屏播报人话「退格」，其余读键面（原站 aria 口径）
      label: key.backspace ? '退格' : key.label,
      onTap: widget.onPressed,
      child: ExcludeSemantics(
        child: _EnterSpaceActivatable(
          onActivate: widget.onPressed,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) {
              setState(() => _down = true);
              widget.onPressed();
            },
            onTapUp: (_) => setState(() => _down = false),
            onTapCancel: () => setState(() => _down = false),
            child: AnimatedScale(
              scale: _down ? .92 : 1,
              duration: const Duration(milliseconds: 120),
              curve: const Cubic(0.32, 0.72, 0, 1),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                curve: const Cubic(0.32, 0.72, 0, 1),
                decoration: BoxDecoration(
                  color: _down ? colors.blueSoft : colors.bg,
                  border: Border.all(color: colors.line),
                  borderRadius: BorderRadius.circular(Tokens.radiusSm),
                ),
                child: Center(
                  child: svg != null
                      ? CustomPaint(
                          // .math-key-svg：26px × --fss
                          size: Size.square(widget.textScaler.scale(26)),
                          painter: _SymbolSvgPainter(svg, colors.ink),
                        )
                      : Text(
                          key.label,
                          softWrap: false,
                          style: TextStyle(
                            // .math-key font-family 首选 LinverseSymbols
                            // （STIX），中文键名（分数/绝对值/向量）回退汉字字体
                            fontFamily: 'LinverseSymbols',
                            fontFamilyFallback: const [
                              'NotoSansIPA',
                              'NotoSansSC',
                              'Roboto',
                            ],
                            fontSize: key.label.length > 2 ? 13 : 17,
                            height: 1,
                            color: colors.ink,
                          ),
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 画 symbolSvgs.ts 的字形轮廓：viewBox 0 0 100 100 缩放到 26px，
/// 路径只有 M/L/H/V/Q/Z 五种命令（生成脚本口径），fill currentColor。
class _SymbolSvgPainter extends CustomPainter {
  const _SymbolSvgPainter(this.data, this.color);

  final String data;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 100, size.height / 100);
    canvas.drawPath(_parseSvgPath(data), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SymbolSvgPainter old) =>
      old.data != data || old.color != color;
}

Path _parseSvgPath(String data) {
  final path = Path();
  final tokens = RegExp(r'[MLHVQZ]|-?\d+(?:\.\d+)?')
      .allMatches(data)
      .map((m) => m.group(0)!)
      .toList();
  var i = 0;
  var x = 0.0, y = 0.0;
  double next() => double.parse(tokens[i++]);
  while (i < tokens.length) {
    switch (tokens[i++]) {
      case 'M':
        x = next();
        y = next();
        path.moveTo(x, y);
        // M 后跟的坐标对按 SVG 规则是隐式 L
        while (i < tokens.length && double.tryParse(tokens[i]) != null) {
          x = next();
          y = next();
          path.lineTo(x, y);
        }
      case 'L':
        x = next();
        y = next();
        path.lineTo(x, y);
      case 'H':
        x = next();
        path.lineTo(x, y);
      case 'V':
        y = next();
        path.lineTo(x, y);
      case 'Q':
        final cx = next(), cy = next();
        x = next();
        y = next();
        path.quadraticBezierTo(cx, cy, x, y);
      case 'Z':
        path.close();
    }
  }
  return path;
}

/// 原站键盘可访问性：Tab 聚焦后 Enter/空格触发（MathKeyboard.tsx onKeyDown）。
/// 只包一层 Focus，不抢焦点、不改外观；指针路径仍走 GestureDetector。
class _EnterSpaceActivatable extends StatelessWidget {
  const _EnterSpaceActivatable({required this.onActivate, required this.child});

  final VoidCallback onActivate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Focus(
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.space)) {
          onActivate();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }
}
