import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/assistant/symbol_keyboard.dart';
import 'package:linverse_app/theme/tokens.dart';

/// 原站 frontend/src/MathKeyboard.tsx GROUPS 全表（8 组 112 键）：
/// (组名, [(键面, 插入文本, caret 偏移；null=落末尾；⌫ 插入文本为空)])。
/// 逐键点按核对，键集/模板/caret 任一处漂移都会红。
const _expectedGroups = <(String, List<(String, String, int?)>)>[
  (
    '数字',
    [
      ('1', '1', null),
      ('2', '2', null),
      ('3', '3', null),
      ('4', '4', null),
      ('5', '5', null),
      ('6', '6', null),
      ('7', '7', null),
      ('8', '8', null),
      ('9', '9', null),
      ('0', '0', null),
      ('.', '.', null),
      ('⌫', '', null),
    ],
  ),
  (
    '常用',
    [
      ('+', '+', null),
      ('−', '−', null),
      ('×', '×', null),
      ('÷', '÷', null),
      ('=', '=', null),
      ('±', '±', null),
      ('·', '·', null),
      ('%', '%', null),
      ('°', '°', null),
      ('(', '(', null),
      (')', ')', null),
      ('[', '[', null),
      (']', ']', null),
      ('!', '!', null),
      ('∠', '∠', null),
      ('，', '，', null),
      ('♀', '♀', null),
      ('♂', '♂', null),
      ('⌫', '', null),
    ],
  ),
  (
    '分数根号',
    [
      ('分数', r'\frac{}{}', 6),
      ('/', '/', null),
      ('√', r'\sqrt{}', 6),
      ('x²', '²', null),
      ('x³', '³', null),
      ('xⁿ', 'x^{}', 3),
      ('xₙ', 'x_{}', 3),
      ('绝对值', '||', 1),
      ('^', '^', null),
      ('_', '_', null),
      ('⌫', '', null),
    ],
  ),
  (
    '函数',
    [
      ('f(x)', 'f(x)', null),
      ('sin(', 'sin()', 4),
      ('cos(', 'cos()', 4),
      ('tan(', 'tan()', 4),
      ('log(', 'log()', 4),
      ('ln(', 'ln()', 3),
      ('lg(', 'lg()', 3),
      ('log底', r'\log_{}()', 6),
      ('e', 'e', null),
      ('e^x', 'e^{}', 3),
      ('⌫', '', null),
    ],
  ),
  (
    '希腊',
    [
      ('π', 'π', null),
      ('α', 'α', null),
      ('β', 'β', null),
      ('γ', 'γ', null),
      ('δ', 'δ', null),
      ('ε', 'ε', null),
      ('θ', 'θ', null),
      ('λ', 'λ', null),
      ('μ', 'μ', null),
      ('φ', 'φ', null),
      ('ω', 'ω', null),
      ('Δ', 'Δ', null),
      ('⌫', '', null),
    ],
  ),
  (
    '集合',
    [
      ('∈', '∈', null),
      ('∉', '∉', null),
      ('∪', '∪', null),
      ('∩', '∩', null),
      ('⊂', '⊂', null),
      ('⊃', '⊃', null),
      ('⊆', '⊆', null),
      ('⊇', '⊇', null),
      ('∅', '∅', null),
      ('∁', '∁', null),
      ('{', '{', null),
      ('}', '}', null),
      ('|', '|', null),
      ('ℕ', 'ℕ', null),
      ('ℤ', 'ℤ', null),
      ('ℚ', 'ℚ', null),
      ('ℝ', 'ℝ', null),
      ('ℂ', 'ℂ', null),
      ('⌫', '', null),
    ],
  ),
  (
    '关系',
    [
      ('<', '<', null),
      ('>', '>', null),
      ('≤', '≤', null),
      ('≥', '≥', null),
      ('≠', '≠', null),
      ('≈', '≈', null),
      ('∞', '∞', null),
      ('∝', '∝', null),
      ('⊥', '⊥', null),
      ('∥', '∥', null),
      ('⌫', '', null),
    ],
  ),
  (
    '微积分逻辑',
    [
      ('→', '→', null),
      ('∑', '∑', null),
      ('∫', '∫', null),
      ('∂', '∂', null),
      ('∇', '∇', null),
      ('∀', '∀', null),
      ('∃', '∃', null),
      ('∴', '∴', null),
      ('∵', '∵', null),
      ('向量', r'\vec{}', 5),
      ('⇒', '⇒', null),
      ('⇔', '⇔', null),
      ('∧', '∧', null),
      ('∨', '∨', null),
      ('¬', '¬', null),
      ('⌫', '', null),
    ],
  ),
];

void main() {
  test('模板键 caret 落点照原站：分数/根号/sin/绝对值/向量', () {
    const base = TextEditingValue(
      text: 'ab',
      selection: TextSelection.collapsed(offset: 1),
    );
    final frac = editSymbol(base, r'\frac{}{}', caret: 6);
    expect(frac.text, r'a\frac{}{}b');
    expect(frac.selection.baseOffset, 7); // 分子花括号里
    expect(editSymbol(base, r'\sqrt{}', caret: 6).selection.baseOffset, 7);
    expect(editSymbol(base, 'sin()', caret: 4).selection.baseOffset, 5);
    expect(editSymbol(base, '||', caret: 1).selection.baseOffset, 2);
    expect(editSymbol(base, r'\vec{}', caret: 5).selection.baseOffset, 6);
    // 不填 caret 落末尾（旧调用兼容），越界 caret 夹回 snippet 内
    expect(editSymbol(base, 'π').selection.baseOffset, 2);
    expect(editSymbol(base, 'π', caret: 99).selection.baseOffset, 2);
    expect(editSymbol(base, 'π', caret: -1).selection.baseOffset, 1);
    // 有选区则替换选区，退格删选区
    const selected = TextEditingValue(
      text: 'abcd',
      selection: TextSelection(baseOffset: 1, extentOffset: 3),
    );
    expect(editSymbol(selected, 'π').text, 'aπd');
    expect(editSymbol(selected, '').text, 'ad');
    expect(editSymbol(selected, '').selection.baseOffset, 1);
    // 退格删光标前字素、光标在开头不动、无光标追加，旧口径不变
    expect(editSymbol(base, '').text, 'b');
    const atStart = TextEditingValue(
      text: 'ab',
      selection: TextSelection.collapsed(offset: 0),
    );
    expect(editSymbol(atStart, '').text, 'ab');
    expect(editSymbol(atStart, '').selection.baseOffset, 0);
    expect(editSymbol(const TextEditingValue(text: '题'), 'π').text, '题π');
    expect(editSymbol(const TextEditingValue(text: '题'), '').text, '');
  });

  testWidgets('8 组 112 键逐键点按：键集/模板插入/caret/每组⌫/无清空', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final input = TextEditingController();
    var closed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SymbolKeyboard(input: input, close: () => closed = true),
        ),
      ),
    );
    expect(find.text('×'), findsOneWidget);

    var total = 0;
    for (final (group, keys) in _expectedGroups) {
      final tab = find.byKey(ValueKey('math-tab-$group'));
      await tester.ensureVisible(tab);
      await tester.tap(tab);
      await tester.pump();
      // 原站没有「清空」，任何一组都不许出现
      expect(find.text('清空'), findsNothing, reason: group);
      final keyWidgets = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('math-key-'),
      );
      expect(keyWidgets, findsNWidgets(keys.length), reason: group);
      expect(find.text('⌫'), findsOneWidget, reason: '$group 末尾退格');
      // 选中 tab：blue-deep + 600 + 13px（.math-tabs button.on）
      final style = tester.widget<Text>(find.text(group)).style!;
      expect(style.color, Tokens.light.blueDeep, reason: group);
      expect(style.fontWeight, FontWeight.w600, reason: group);
      expect(style.fontSize, 13);

      for (final (label, snippet, caret) in keys) {
        final key = find.byKey(ValueKey('math-key-$label'));
        expect(key, findsOneWidget, reason: '$group/$label');
        if (snippet.isEmpty) {
          // ⌫：删光标前一个字，光标跟上
          input.value = const TextEditingValue(
            text: 'ab',
            selection: TextSelection.collapsed(offset: 2),
          );
          await tester.tap(key);
          await tester.pump();
          expect(input.text, 'a', reason: '$group/⌫');
          expect(input.selection.baseOffset, 1, reason: '$group/⌫');
        } else {
          input.value = const TextEditingValue(
            text: '',
            selection: TextSelection.collapsed(offset: 0),
          );
          await tester.tap(key);
          await tester.pump();
          expect(input.text, snippet, reason: '$group/$label 插入');
          expect(
            input.selection.baseOffset,
            caret ?? snippet.length,
            reason: '$group/$label caret',
          );
        }
        total++;
      }
    }
    expect(total, 112);

    await tester.tap(find.text('×'));
    expect(closed, isTrue);
  });

  testWidgets('点键在光标处插入模板并定位、退格删光标前、按下 scale .92', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final input = TextEditingController(text: 'ab')
      ..selection = const TextSelection.collapsed(offset: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SymbolKeyboard(input: input, close: () {}),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('math-tab-分数根号')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('math-key-分数')));
    await tester.pump();
    expect(input.text, r'a\frac{}{}b');
    expect(input.selection.baseOffset, 7);

    await tester.tap(find.byKey(const ValueKey('math-tab-函数')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('math-key-sin(')));
    await tester.pump();
    expect(input.text, r'a\frac{sin()}{}b');
    expect(input.selection.baseOffset, 11); // sin( 括号内

    // 按下未松手：scale .92（.math-key:active）
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('math-key-⌫'))),
    );
    await tester.pump();
    final scales = tester
        .widgetList<AnimatedScale>(find.byType(AnimatedScale))
        .map((w) => w.scale);
    expect(scales, contains(.92));
    await gesture.up();
    await tester.pump();
    // ⌫ 在 pointerdown 已执行：删掉光标前的 '('
    expect(input.text, r'a\frac{sin)}{}b');
    expect(input.selection.baseOffset, 10);
  });

  testWidgets('未聚焦光标在开头：追加/删末尾；已聚焦光标在开头：插开头', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final input = TextEditingController(text: 'ab')
      ..selection = const TextSelection.collapsed(offset: 0);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(controller: input),
              SymbolKeyboard(input: input, close: () {}),
            ],
          ),
        ),
      ),
    );

    // 没点过输入框就先点符号：原站 caretRange 按追加到末尾
    await tester.tap(find.byKey(const ValueKey('math-key-1')));
    await tester.pump();
    expect(input.text, 'ab1');
    expect(input.selection.baseOffset, 3);

    input.value = const TextEditingValue(
      text: 'ab',
      selection: TextSelection.collapsed(offset: 0),
    );
    await tester.tap(find.byKey(const ValueKey('math-key-⌫')));
    await tester.pump();
    expect(input.text, 'a');
    expect(input.selection.baseOffset, 1);

    // 聚焦输入框、光标就在开头：照原样插在开头
    await tester.tap(find.byType(TextField));
    await tester.pump();
    input.value = const TextEditingValue(
      text: 'ab',
      selection: TextSelection.collapsed(offset: 0),
    );
    await tester.tap(find.byKey(const ValueKey('math-key-1')));
    await tester.pump();
    expect(input.text, '1ab');
    expect(input.selection.baseOffset, 1);
  });

  testWidgets('原生输入焦点实时决定零位光标插入和退格，不依赖 Flutter 焦点', (tester) async {
    final input = TextEditingController(text: 'ab')
      ..selection = const TextSelection.collapsed(offset: 0);
    addTearDown(input.dispose);
    var focused = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SymbolKeyboard(
            input: input,
            close: () {},
            isNativeFocused: () => focused,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('math-key-⌫')));
    expect(input.text, 'ab');
    await tester.tap(find.byKey(const ValueKey('math-key-1')));
    expect(input.text, '1ab');
    expect(input.selection.baseOffset, 1);
    input.selection = const TextSelection.collapsed(offset: 0);
    focused = false;
    await tester.tap(find.byKey(const ValueKey('math-key-⌫')));
    expect(input.text, '1a');
    expect(input.selection.baseOffset, 2);
  });

  testWidgets('字号档大（--fss 1.125）：行高/SVG 键帽跟缩放，关闭× 不缩放', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final input = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            textScaler: TextScaler.linear(1.125),
          ),
          child: Scaffold(
            body: SymbolKeyboard(input: input, close: () {}),
          ),
        ),
      ),
    );

    // 数字组首行含 SVG 键帽「.」：行高 = 26×1.125 + padding/border 20
    final dotKey = find.byKey(const ValueKey('math-key-.'));
    expect(tester.getSize(dotKey).height, closeTo(49.25, .01));
    final paint = tester.widget<CustomPaint>(
      find.descendant(of: dotKey, matching: find.byType(CustomPaint)),
    );
    expect(paint.size, const Size.square(29.25));
    // .math-close 20px 没乘 --fss
    expect(
      tester.widget<Text>(find.text('×')).textScaler,
      TextScaler.noScaling,
    );
    // .math-key 键面字体首选 LinverseSymbols
    final oneStyle = tester.widget<Text>(find.text('1')).style!;
    expect(oneStyle.fontFamily, 'LinverseSymbols');
    expect(oneStyle.fontSize, 17);
  });
}
