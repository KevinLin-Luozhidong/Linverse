import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/assistant/symbol_keyboard.dart';
import 'package:linverse_app/theme/tokens.dart';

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
    // 退格删选区/字素、无光标追加，旧口径不变
    expect(editSymbol(base, '').text, 'b');
    expect(editSymbol(const TextEditingValue(text: '题'), 'π').text, '题π');
  });

  testWidgets('8 组 112 键逐组核对、每组末尾⌫、无自创清空、关闭×', (tester) async {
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
    expect(find.text('清空'), findsNothing);
    expect(find.text('×'), findsOneWidget);

    const expected = {
      '数字': 12,
      '常用': 19,
      '分数根号': 11,
      '函数': 11,
      '希腊': 13,
      '集合': 19,
      '关系': 11,
      '微积分逻辑': 16,
    };
    var total = 0;
    for (final entry in expected.entries) {
      final tab = find.byKey(ValueKey('math-tab-${entry.key}'));
      await tester.ensureVisible(tab);
      await tester.tap(tab);
      await tester.pump();
      final keys = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('math-key-'),
      );
      expect(keys, findsNWidgets(entry.value), reason: entry.key);
      expect(find.text('⌫'), findsOneWidget, reason: '${entry.key} 末尾退格');
      total += entry.value;
      // 选中 tab：blue-deep + 600；未选中 ink3 + 400（.math-tabs button.on）
      final style = tester.widget<Text>(find.text(entry.key)).style!;
      expect(style.color, Tokens.light.blueDeep, reason: entry.key);
      expect(style.fontWeight, FontWeight.w700, reason: entry.key);
      expect(style.fontSize, 13);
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
}
