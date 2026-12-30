import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 60));
    await pump(const Duration(milliseconds: 300));
  }
}

void main() {
  for (final width in [390.0, 1023.0, 1024.0]) {
    testWidgets('三栏切换与二级返回：宽 $width', (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 720));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const LinverseApp());
      await tester.settle();
      expect(
        find.byKey(ValueKey(width < 1024 ? 'app-tabbar' : 'app-sidebar')),
        findsOneWidget,
      );
      // 原站欢迎文案「随时问问题」（标题 + 输入占位各一份）
      expect(find.text('随时问问题'), findsWidgets);
      for (final label in ['学习工具', '个人中心', 'AI助手']) {
        await tester.tap(find.text(label).last);
        await tester.settle();
        expect(
          find.text(switch (label) {
            'AI助手' => '随时问问题',
            // 原站工具首页标题「学习工具」（与底栏同名，多份）
            '学习工具' => '左右滑动选一个工具，点开直接进',
            // 原站个人中心横幅「个人中心」（与底栏同名，多份）
            _ => '个人中心',
          }),
          findsWidgets,
        );
        if (label == '学习工具') {
          final card = find.text('查漏补缺');
          // 原站横滑大卡（rail 占宽后内容区 <1024，三档都是横滑），
          // 未滑到的卡不在树里，先横滑露出
          await tester.scrollUntilVisible(
            card,
            250,
            scrollable: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
            ),
          );
          await tester.settle();
          await tester.tap(card);
          await tester.settle();
          // 未接入走原站空态，不写「尚未接入」
          expect(find.text('题库还没入库，稍后再来'), findsOneWidget);
          await tester.tap(find.bySemanticsLabel('返回选择工具'));
          await tester.settle();
          expect(find.text('左右滑动选一个工具，点开直接进'), findsWidgets);
        }
      }
    });
  }
}
