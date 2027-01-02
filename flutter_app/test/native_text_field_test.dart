import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/platform/native_text_field.dart';
import 'package:linverse_app/theme/app_theme.dart';

void main() {
  testWidgets('非原生路径透传输入、提交、焦点和密码行为', (tester) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    final changes = <String>[];
    final submissions = <String>[];
    final focusChanges = <bool>[];
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: NativeTextInput(
            group: 'test-form',
            fieldKey: 'password',
            controller: controller,
            focusNode: focusNode,
            label: '密码',
            hint: '输入密码',
            obscure: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 13,
              vertical: 11,
            ),
            textInputAction: TextInputAction.done,
            onChanged: changes.add,
            onSubmitted: submissions.add,
            onFocusChange: focusChanges.add,
          ),
        ),
      ),
    );

    expect(
      tester.widget<EditableText>(find.byType(EditableText)).obscureText,
      isTrue,
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(focusChanges, contains(true));
    await tester.enterText(find.byType(TextField), 'secret');
    expect(changes, ['secret']);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(submissions, ['secret']);
    focusNode.unfocus();
    await tester.pump();
    expect(focusChanges.last, isFalse);
  });

  testWidgets('非原生路径保留多行约束与玻璃包装', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: NativeTextInput(
            group: 'test-multiline',
            fieldKey: 'body',
            controller: controller,
            label: '正文',
            hint: '输入正文',
            minLines: 2,
            maxLines: 4,
            contentPadding: const EdgeInsets.all(12),
            glassBorderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.minLines, 2);
    expect(field.maxLines, 4);
    expect(find.byType(EditableText), findsOneWidget);
    expect(find.byType(DecoratedBox), findsWidgets);
    await tester.enterText(find.byType(TextField), '第一行\n第二行');
    await tester.pump();
  });
}
