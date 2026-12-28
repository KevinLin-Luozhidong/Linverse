import 'package:flutter/material.dart';

const _groups = {
  '常用': [
    'π',
    '√',
    '²',
    '³',
    '±',
    '×',
    '÷',
    '≠',
    '≤',
    '≥',
    '∞',
    '°',
    '(',
    ')',
    '^',
    '/',
  ],
  '希腊': [
    'α',
    'β',
    'γ',
    'δ',
    'ε',
    'θ',
    'λ',
    'μ',
    'π',
    'ρ',
    'σ',
    'φ',
    'ω',
    'Δ',
    'Σ',
    'Ω',
  ],
  '运算': [
    '+',
    '−',
    '×',
    '÷',
    '=',
    '≈',
    '∝',
    '∑',
    '∫',
    '∏',
    '∛',
    '!',
    '|',
    '%',
    '·',
    '→',
  ],
  '函数': [
    'sin',
    'cos',
    'tan',
    'cot',
    'log',
    'ln',
    'lg',
    'lim',
    'f(x)',
    'exp',
    '′',
    'e',
  ],
  '集合': [
    '∈',
    '∉',
    '⊆',
    '⊂',
    '∪',
    '∩',
    '∅',
    'ℕ',
    'ℤ',
    'ℚ',
    'ℝ',
    '∀',
    '∃',
    '⇒',
    '⇔',
  ],
  '几何': ['∠', '△', '⊥', '∥', '≌', '∽', '⊙', '∴', '∵'],
};

TextEditingValue editSymbol(TextEditingValue value, String symbol) {
  final text = value.text;
  final selection = value.selection;
  final valid = selection.isValid && selection.end <= text.length;
  final end = valid ? selection.end : text.length;
  var start = valid ? selection.start : end;
  if (symbol.isEmpty && start == end && start > 0) {
    start -= text.substring(0, start).characters.last.length;
  }
  return TextEditingValue(
    text: text.replaceRange(start, end, symbol),
    selection: TextSelection.collapsed(offset: start + symbol.length),
  );
}

class SymbolKeyboard extends StatefulWidget {
  const SymbolKeyboard({super.key, required this.input, required this.close});

  final TextEditingController input;
  final VoidCallback close;

  @override
  State<SymbolKeyboard> createState() => _SymbolKeyboardState();
}

class _SymbolKeyboardState extends State<SymbolKeyboard> {
  String group = _groups.keys.first;

  void edit(String symbol) {
    widget.input.value = editSymbol(widget.input.value, symbol);
  }

  @override
  Widget build(BuildContext context) {
    final keys = _groups[group]!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  spacing: 6,
                  children: [
                    for (final name in _groups.keys)
                      ChoiceChip(
                        label: Text(name),
                        selected: group == name,
                        showCheckmark: false,
                        onSelected: (_) => setState(() => group = name),
                      ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: '关闭符号键盘',
              onPressed: widget.close,
              icon: const Icon(Icons.keyboard_hide_outlined),
            ),
          ],
        ),
        SizedBox(
          height: 144,
          child: GridView.extent(
            key: ValueKey(group),
            primary: false,
            padding: EdgeInsets.zero,
            maxCrossAxisExtent: 64,
            mainAxisExtent: 48,
            children: [
              for (final symbol in keys)
                TextButton(
                  style: TextButton.styleFrom(padding: const EdgeInsets.all(4)),
                  onPressed: () => edit(symbol),
                  child: FittedBox(
                    child: Text(symbol, style: const TextStyle(fontSize: 18)),
                  ),
                ),
            ],
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(onPressed: widget.input.clear, child: const Text('清空')),
            IconButton(
              tooltip: '删除',
              onPressed: () => edit(''),
              icon: const Icon(Icons.backspace_outlined),
            ),
          ],
        ),
      ],
    );
  }
}
