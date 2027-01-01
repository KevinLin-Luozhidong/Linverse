import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/auth/auth_form.dart';
import 'package:linverse_app/auth/repository.dart';
import 'package:linverse_app/platform/clipboard_anchor.dart';
import 'package:linverse_app/routing/app_router.dart';
import 'package:linverse_app/theme/app_theme.dart';

const address = 'student@example.org';
const secret = 'studyMore';
const student = (email: address, username: 'student', nickname: 'Learner');
const updated = (message: '资料更新成功', requiresLogin: false);

class FakeAuth extends UnavailableAuthRepository {
  Account? current;
  PasswordLogin? login;
  CodeLogin? codeLogin;
  ResetPassword? reset;
  ChangeEmail? changed;
  bool? all;
  int registrations = 0;
  int resends = 0;
  int verifications = 0;
  String? validTicket;
  int sends = 0;
  Completer<void>? pending;
  @override
  Future<Account?> currentAccount() async => current;
  @override
  Future<void> loginWithPassword(PasswordLogin request) async {
    login = request;
    if (request.password != secret) {
      throw const AuthFailure(AuthError.credentials);
    }
    current = student;
  }

  @override
  Future<void> sendLoginCode(String email) async {
    sends++;
    await pending?.future;
  }

  @override
  Future<void> loginWithCode(CodeLogin request) async {
    codeLogin = request;
    current = student;
  }

  @override
  Future<void> startRegistration(Registration request) async {
    registrations++;
  }

  @override
  Future<void> resendRegistrationCode(String email) async {
    resends++;
    validTicket = null;
  }

  @override
  Future<String> verifyRegistration(EmailCode request) async {
    verifications++;
    final ticket = 'verified-$verifications';
    validTicket = ticket;
    return ticket;
  }

  @override
  Future<AuthResult> finishRegistration(Profile request) async {
    if (request.username == 'taken') {
      throw const AuthFailure(AuthError.usernameTaken);
    }
    if (request.verification != validTicket) {
      throw const AuthFailure(AuthError.expired);
    }
    return (message: '已创建账号', requiresLogin: true);
  }

  @override
  Future<void> sendRecoveryCode(String email) async {}
  @override
  Future<void> resetPassword(ResetPassword request) async {
    reset = request;
  }

  @override
  Future<AuthResult> changePassword(ChangePassword request) async =>
      (message: '请重新登录', requiresLogin: true);
  @override
  Future<AuthResult> changeUsername(ChangeUsername request) async {
    current = (email: address, username: request.username, nickname: null);
    return updated;
  }

  @override
  Future<void> sendOldEmailCode(String password) async {}
  @override
  Future<void> sendNewEmailCode(
    ({String password, String email}) request,
  ) async {}
  @override
  Future<AuthResult> changeEmail(ChangeEmail request) async {
    changed = request;
    return updated;
  }

  @override
  Future<AuthResult> logout({required bool allDevices}) async {
    all = allDevices;
    current = null;
    return (message: '已退出', requiresLogin: true);
  }
}

extension on WidgetTester {
  Future<void> keyboardInset(double height) async {
    view.devicePixelRatio = 1;
    view.viewInsets = FakeViewPadding(bottom: height);
    await settle();
    await settle();
  }

  // 个人中心未登录骨架屏 shimmer 无限动画，pumpAndSettle 会卡住
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 100));
    await pump(const Duration(milliseconds: 450));
  }

  Future<void> open(String route, AuthRepository repository) async {
    await binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => binding.setSurfaceSize(null));
    await pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        initialRoute: route,
        onGenerateInitialRoutes: (name) =>
            AppRouter.initialRoutes(name, repository: repository),
        onGenerateRoute: (settings) =>
            AppRouter.generate(settings, repository: repository),
      ),
    );
    await settle();
  }

  Future<void> tapLabel(String text) async {
    final target = find.text(text).last;
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }

  Future<void> fill(int index, String value) async {
    final target = find.byType(TextFormField).at(index);
    await ensureVisible(target);
    await enterText(target, value);
    await settle();
  }

  void expectOnlyRoute(String name) {
    final route = ModalRoute.of(element(find.byType(Scaffold).last))!;
    expect(route.settings.name, name);
    expect(route.isFirst, isTrue);
  }

  Future<void> openRegistrationProfile(AuthRepository repository) async {
    await open('/register', repository);
    await fill(0, address);
    await fill(1, secret);
    await fill(2, secret);
    await tapLabel('发送验证码');
    await fill(0, '012345');
    await tapLabel('下一步');
  }

  Future<void> completeRecovery() async {
    await fill(0, address);
    await tapLabel('发送验证码');
    expect(find.text('如符合条件，验证码已发送。'), findsOneWidget);
    await fill(0, '123456');
    await fill(1, secret);
    await fill(2, secret);
    await tapLabel('重置密码');
    expect(find.text('密码已重置'), findsOneWidget);
  }
}

void main() {
  test('无键盘不滚动，键盘弹出后按按钮实际底边滚动', () {
    double delta(double keyboard) => authRevealDelta(
      screenHeight: 844,
      keyboard: keyboard,
      viewportTop: 64,
      field: const Rect.fromLTWH(36, 240, 318, 48),
      buttonBottom: 540,
    );
    expect(delta(0), 0);
    expect(delta(336), 120);
    expect(540 - delta(336), lessThanOrEqualTo(844 - 336 - 56 - 32));
  });

  testWidgets('390×844 邮箱聚焦后键盘迟到，关键行和登录按钮均露出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    await tester.open('/login', FakeAuth());
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.settle();
    final email = find.byType(TextFormField).first;
    final login = find.widgetWithText(FilledButton, '登录');
    final before = tester.getTopLeft(email).dy;
    await tester.showKeyboard(email);
    await tester.settle();
    expect(tester.getTopLeft(email).dy, before);
    expect(tester.getBottomLeft(login).dy, greaterThan(452));
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    await tester.settle();
    await tester.settle();
    final media = MediaQuery.of(tester.element(email));
    expect(media.size, const Size(390, 844));
    expect(media.viewInsets.bottom, 336);
    expect(tester.getTopLeft(email).dy, lessThan(before));
    expect(
      tester.getTopLeft(email).dy,
      greaterThanOrEqualTo(
        tester.getTopLeft(find.byType(SingleChildScrollView).last).dy,
      ),
    );
    for (final target in [
      email,
      find.text('记住登录'),
      find.text('忘记密码？'),
      login,
    ]) {
      expect(tester.getBottomLeft(target).dy, lessThanOrEqualTo(420));
    }
    tester.view.viewInsets = const FakeViewPadding(bottom: 120);
    await tester.pump(const Duration(milliseconds: 30));
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.pump(const Duration(milliseconds: 30));
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    await tester.settle();
    await tester.settle();
    expect(tester.getBottomLeft(login).dy, lessThanOrEqualTo(420));
    expect(
      tester.getTopLeft(email).dy,
      greaterThanOrEqualTo(
        tester.getTopLeft(find.byType(SingleChildScrollView).last).dy + 12,
      ),
    );
  });

  testWidgets('桌面空框首次和再次点击均不读剪贴板', (tester) async {
    debugClipboardAnchor = (_, viewSize) =>
        throw StateError('Desktop must not move the clipboard anchor');
    addTearDown(() => debugClipboardAnchor = null);
    final messenger = tester.binding.defaultBinaryMessenger;
    var reads = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') reads++;
      if (call.method == 'Clipboard.hasStrings') return {'value': false};
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.open('/login', FakeAuth());
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.keyboardInset(336);
    final field = find.byType(TextFormField).first;
    await tester.tap(field);
    await tester.settle();
    await tester.tap(field);
    await tester.settle();
    await tester.enterText(field, address);
    await tester.tap(field);
    await tester.settle();
    expect(reads, 0);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets(
    '移动端首次点空框只聚焦，再点才读取粘贴，等待时不重入',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final pending = Completer<String>();
      final events = <String>[];
      debugClipboardAnchor = (caret, viewSize) {
        final editable = tester.state<EditableTextState>(
          find.byType(EditableText).first,
        );
        final render = editable.renderEditable;
        expect(
          caret,
          MatrixUtils.transformRect(
            render.getTransformTo(null),
            render.getLocalRectForCaret(
              editable.textEditingValue.selection.extent,
            ),
          ),
        );
        expect(
          viewSize,
          tester.view.physicalSize / tester.view.devicePixelRatio,
        );
        events.add('align');
        return () => events.add('restore');
      };
      addTearDown(() => debugClipboardAnchor = null);
      var reads = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.hasStrings') return {'value': false};
        if (call.method != 'Clipboard.getData') return null;
        events.add('read');
        reads++;
        return {'text': await pending.future};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.open('/login', FakeAuth());
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.view.resetDevicePixelRatio);
      final field = find.byType(TextFormField).first;
      await tester.tap(field);
      await tester.settle();
      expect(find.text('Paste'), findsNothing);
      expect(reads, 0);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).first)
            .focusNode
            .hasFocus,
        isTrue,
      );
      await tester.tap(field);
      await tester.settle();
      expect(reads, 0);
      expect(events, isEmpty);
      await tester.keyboardInset(336);
      await tester.tap(field);
      await tester.settle();
      expect(reads, 1);
      expect(events, ['align', 'read']);
      await tester.tap(field);
      await tester.settle();
      expect(reads, 1);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
      pending.complete(address);
      await tester.settle();
      expect(events, ['align', 'read', 'restore']);
      expect(find.text(address), findsOneWidget);
      expect(find.text('Paste'), findsNothing);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  for (final denied in [true, false]) {
    testWidgets(denied ? '系统粘贴失败仍恢复光标锚点' : '系统粘贴取消返回空值仍恢复光标锚点', (tester) async {
      final events = <String>[];
      debugClipboardAnchor = (_, viewSize) {
        events.add('align');
        return () => events.add('restore');
      };
      addTearDown(() => debugClipboardAnchor = null);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.hasStrings') return {'value': false};
        if (call.method != 'Clipboard.getData') return null;
        events.add('read');
        if (denied) throw PlatformException(code: 'denied');
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.open('/login', FakeAuth());
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.view.resetDevicePixelRatio);
      final field = find.byType(TextFormField).first;
      await tester.tap(field);
      await tester.settle();
      expect(events, isEmpty);
      await tester.keyboardInset(336);
      await tester.tap(field);
      await tester.settle();
      expect(events, ['align', 'read', 'restore']);
      expect(tester.takeException(), isNull);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  testWidgets(
    '移动端非空框首次点击只定位，再点光标插入，有选区则替换',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      var reads = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.hasStrings') return {'value': false};
        if (call.method != 'Clipboard.getData') return null;
        reads++;
        return {'text': 'XY'};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.open('/login', FakeAuth());
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.view.resetDevicePixelRatio);
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText).first,
      );
      final controller = editable.widget.controller;
      controller.text = 'ab cd';
      await tester.settle();
      final render = editable.renderEditable;
      var caret = render.localToGlobal(
        render.getLocalRectForCaret(const TextPosition(offset: 2)).center,
      );
      expect(editable.widget.focusNode.hasFocus, isFalse);
      await tester.tapAt(caret);
      await tester.settle();
      expect(editable.widget.focusNode.hasFocus, isTrue);
      expect(reads, 0);
      expect(controller.selection, const TextSelection.collapsed(offset: 2));
      await tester.keyboardInset(336);
      caret = render.localToGlobal(
        render.getLocalRectForCaret(const TextPosition(offset: 2)).center,
      );
      await tester.tapAt(caret);
      await tester.settle();
      expect(reads, 1);
      expect(controller.text, 'abXY cd');
      expect(controller.selection, const TextSelection.collapsed(offset: 4));
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
      controller.selection = const TextSelection(
        baseOffset: 4,
        extentOffset: 1,
      );
      await tester.settle();
      await tester.tapAt(caret);
      await tester.settle();
      expect(reads, 2);
      expect(controller.text, 'aXY cd');
      expect(controller.selection, const TextSelection.collapsed(offset: 3));
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    '移动端切到验证码框首次只聚焦，再点才读取并过滤空格横线及限长',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      var reads = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.hasStrings') return {'value': false};
        if (call.method != 'Clipboard.getData') return null;
        reads++;
        return {'text': '01 2-3a4567'};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.open('/login', FakeAuth());
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.keyboardInset(336);
      await tester.tapLabel('验证码登录');
      await tester.showKeyboard(find.byType(TextFormField).first);
      await tester.settle();
      final field = find.byType(TextFormField).at(1);
      final code = tester.widget<EditableText>(find.byType(EditableText).at(1));
      expect(code.focusNode.hasFocus, isFalse);
      expect(code.keyboardType, TextInputType.number);
      await tester.tap(field);
      await tester.settle();
      expect(code.focusNode.hasFocus, isTrue);
      expect(reads, 0);
      expect(code.controller.text, isEmpty);
      await tester.tap(field);
      await tester.settle();
      expect(reads, 1);
      expect(code.controller.text, '012345');
      expect(find.text('Paste'), findsNothing);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  for (final codeLogin in [false, true]) {
    testWidgets(
      '${codeLogin ? '验证码' : '邮箱'}保留焦点收键盘后不读，键盘稳定后再点才读',
      (tester) async {
        final messenger = tester.binding.defaultBinaryMessenger;
        var reads = 0;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.hasStrings') return {'value': false};
          if (call.method != 'Clipboard.getData') return null;
          reads++;
          return {'text': codeLogin ? '01 2-3a4567' : address};
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        addTearDown(tester.view.resetViewInsets);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.open('/login', FakeAuth());
        if (codeLogin) await tester.tapLabel('验证码登录');
        final field = find.byType(TextFormField).at(codeLogin ? 1 : 0);
        await tester.showKeyboard(field);
        await tester.keyboardInset(336);
        final editable = tester.widget<EditableText>(
          find.byType(EditableText).at(codeLogin ? 1 : 0),
        );
        await tester.keyboardInset(0);
        expect(editable.focusNode.hasFocus, isTrue);
        await tester.tap(field);
        await tester.settle();
        expect(reads, 0);
        await tester.keyboardInset(80);
        await tester.tap(field);
        await tester.settle();
        expect(reads, 0);
        await tester.keyboardInset(336);
        tester.view.viewInsets = const FakeViewPadding(bottom: 240);
        await tester.pump();
        final down = await tester.startGesture(tester.getCenter(field));
        tester.view.viewInsets = const FakeViewPadding(bottom: 336);
        await tester.settle();
        await down.up();
        await tester.settle();
        expect(reads, 0);
        final cancelled = await tester.startGesture(tester.getCenter(field));
        await cancelled.cancel();
        await tester.settle();
        expect(reads, 0);
        await tester.tap(field);
        await tester.settle();
        expect(reads, 1);
        expect(editable.controller.text, codeLogin ? '012345' : address);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  testWidgets('密码粘贴被拒后可重试，验证码粘贴仍过滤并限长', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    String? clipboard;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.hasStrings') return {'value': false};
      if (call.method != 'Clipboard.getData') return null;
      if (clipboard == null) throw PlatformException(code: 'denied');
      return {'text': clipboard};
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.open('/login', FakeAuth());
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.keyboardInset(336);
    final field = find.byType(TextFormField).at(1);
    Future<void> paste() async {
      await tester.tap(field);
      await tester.settle();
      expect(find.text('Paste'), findsNothing);
    }

    await tester.showKeyboard(field);
    await tester.settle();
    await paste();
    expect(
      find.text(const AuthFailure(AuthError.unknown).message),
      findsNothing,
    );
    clipboard = '';
    await paste();
    expect(
      find.text(const AuthFailure(AuthError.unknown).message),
      findsNothing,
    );
    clipboard = secret;
    await paste();
    final password = tester.widget<EditableText>(
      find.byType(EditableText).at(1),
    );
    expect(password.obscureText, isTrue);
    expect(password.controller.text, secret);
    await tester.tapLabel('验证码登录');
    await tester.showKeyboard(field);
    await tester.settle();
    clipboard = '01-23a4567';
    await paste();
    expect(find.text('012345'), findsOneWidget);
    await tester.enterText(field, '01');
    await tester.settle();
    clipboard = '2-3a4567';
    await paste();
    expect(find.text('012345'), findsOneWidget);
  });

  testWidgets('默认未接入；账号页直达入口', (tester) async {
    await tester.pumpWidget(const LinverseApp(initialRoute: '/account'));
    await tester.settle();
    // 未接入走合理错误表达，不上屏「尚未接入」整屏
    expect(find.text('暂时无法读取账号。'), findsOneWidget);
    expect(find.text('重新读取'), findsOneWidget);
    await tester.tapLabel('去登录');
    await tester.fill(0, address);
    await tester.fill(1, secret);
    await tester.tapLabel('登录');
    expect(find.text('暂时无法完成，请稍后再试。'), findsOneWidget);
  });
  testWidgets('登录标签保留邮箱，失败不枚举，用户名登录成功', (tester) async {
    final fake = FakeAuth();
    await tester.open('/login', fake);
    await tester.fill(0, address);
    await tester.tapLabel('验证码登录');
    expect(find.text(address), findsOneWidget);
    await tester.tapLabel('密码登录');
    expect(find.text(address), findsOneWidget);
    await tester.fill(1, 'incorrect');
    await tester.tapLabel('登录');
    expect(fake.login?.kind, IdentifierKind.email);
    expect(find.text('账号或密码错误。'), findsOneWidget);
    await tester.fill(0, 'student');
    await tester.fill(1, secret);
    await tester.tapLabel('记住登录');
    await tester.tapLabel('登录');
    expect(fake.login?.kind, IdentifierKind.username);
    expect(fake.login?.remember, isTrue);
    tester.expectOnlyRoute('/');
    expect(find.text('随时问问题'), findsWidgets);
  });
  testWidgets('验证码登录只收邮箱，发码防重入与倒计时', (tester) async {
    final fake = FakeAuth()..pending = Completer<void>();
    await tester.open('/login', fake);
    await tester.tapLabel('验证码登录');
    await tester.fill(0, 'student');
    await tester.tapLabel('发送验证码');
    expect(fake.sends, 0);
    await tester.fill(0, address);
    await tester.tap(find.text('发送验证码'));
    await tester.pump();
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '发送验证码'))
          .onPressed,
      isNull,
    );
    fake.pending!.complete();
    await tester.settle();
    expect(find.textContaining('秒后重发'), findsOneWidget);
    await tester.pump(const Duration(seconds: 60));
    expect(find.text('发送验证码'), findsOneWidget);
    await tester.fill(1, '012345');
    await tester.tapLabel('登录');
    expect(fake.codeLogin, (email: address, code: '012345', remember: false));
    expect(fake.registrations, 0);
    tester.expectOnlyRoute('/');
  });
  testWidgets('注册校验、独立重发与返回清空密码', (tester) async {
    final fake = FakeAuth();
    await tester.open('/register', fake);
    await tester.fill(0, address);
    await tester.fill(1, secret);
    await tester.fill(2, 'different');
    await tester.tapLabel('发送验证码');
    expect(find.text('两次密码不一致。'), findsOneWidget);
    expect(fake.registrations, 0);
    await tester.fill(2, secret);
    await tester.tapLabel('发送验证码');
    await tester.pump(const Duration(seconds: 60));
    await tester.tapLabel('重新发送');
    expect(fake.registrations, 1);
    expect(fake.resends, 1);
    await tester.pageBack();
    await tester.settle();
    expect(
      tester
          .widget<TextFormField>(find.byType(TextFormField).at(1))
          .controller!
          .text,
      isEmpty,
    );
    await tester.pageBack();
    await tester.settle();
  });
  testWidgets('注册冲突只重选用户名，返回保留验证', (tester) async {
    final fake = FakeAuth();
    await tester.openRegistrationProfile(fake);
    await tester.fill(0, 'taken');
    await tester.tapLabel('完成注册');
    expect(find.textContaining('已被使用'), findsOneWidget);
    await tester.pageBack();
    await tester.settle();
    await tester.tapLabel('下一步');
    await tester.fill(0, 'student');
    await tester.tapLabel('完成注册');
    expect(find.text('欢迎信将由后端自动发送。'), findsOneWidget);
    expect(fake.registrations, 1);
    expect(fake.verifications, 1);
    await tester.tapLabel('开始使用');
    expect(find.text('密码登录'), findsOneWidget);
  });
  testWidgets('注册已验证后重发成功，必须重新输入并验证新码', (tester) async {
    final fake = FakeAuth();
    await tester.openRegistrationProfile(fake);
    await tester.pageBack();
    await tester.settle();
    expect(find.text('邮箱已验证。'), findsOneWidget);
    await tester.pump(const Duration(seconds: 60));
    await tester.tapLabel('重新发送');
    expect(fake.resends, 1);
    expect(find.text('邮箱已验证。'), findsNothing);
    await tester.tapLabel('下一步');
    expect(find.text('请输入 6 位数字验证码。'), findsOneWidget);
    expect(fake.verifications, 1);
    await tester.fill(0, '654321');
    await tester.tapLabel('下一步');
    expect(fake.verifications, 2);
    await tester.fill(0, 'student');
    await tester.tapLabel('完成注册');
    expect(find.text('注册成功'), findsOneWidget);
  });
  testWidgets('完成注册时验证过期，回到验证码输入并支持重发和重新验证', (tester) async {
    final fake = FakeAuth();
    await tester.openRegistrationProfile(fake);
    await tester.fill(0, 'student');
    fake.validTicket = null;
    await tester.tapLabel('完成注册');
    expect(find.text('验证已过期，请重新验证。'), findsOneWidget);
    expect(find.byKey(const ValueKey('code')), findsOneWidget);
    await tester.pump(const Duration(seconds: 60));
    await tester.tapLabel('重新发送');
    expect(fake.resends, 1);
    await tester.fill(0, '654321');
    await tester.tapLabel('下一步');
    expect(fake.verifications, 2);
    expect(find.text('student'), findsOneWidget);
    await tester.tapLabel('完成注册');
    expect(find.text('注册成功'), findsOneWidget);
  });
  testWidgets('找回密码要求重新登录', (tester) async {
    final fake = FakeAuth();
    await tester.open('/recover', fake);
    await tester.completeRecovery();
    expect(fake.reset, (email: address, code: '123456', password: secret));
    await tester.tapLabel('重新登录');
    tester.expectOnlyRoute('/login');
    expect(find.text('密码登录'), findsOneWidget);
  });
  testWidgets('直接找回密码后顶部返回进入登录页而非个人中心', (tester) async {
    await tester.open('/recover', FakeAuth());
    await tester.completeRecovery();
    await tester.pageBack();
    await tester.settle();
    tester.expectOnlyRoute('/login');
  });
  testWidgets('从账号页找回密码后系统返回进入登录页并清栈', (tester) async {
    await tester.open('/account', FakeAuth());
    await tester.tapLabel('去登录');
    await tester.tapLabel('忘记密码？');
    await tester.completeRecovery();
    await tester.binding.handlePopRoute();
    await tester.settle();
    tester.expectOnlyRoute('/login');
  });
  testWidgets('注入未登录账号，桌面显示学习装饰', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      LinverseApp(repository: FakeAuth(), initialRoute: '/account'),
    );
    await tester.settle();
    expect(find.byIcon(Icons.auto_stories_rounded), findsOneWidget);
    expect(find.text('AI 学习助手 · 33 本课本在库'), findsOneWidget);
    expect(find.text('请登录后管理账号。'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
  });
  testWidgets('修改用户名、双验证码换绑、改密重新登录', (tester) async {
    final fake = FakeAuth()..current = student;
    await tester.open('/account', fake);
    await tester.tapLabel('修改用户名');
    await tester.fill(0, 'student2');
    await tester.fill(1, secret);
    await tester.tapLabel('保存修改');
    expect(find.text('student2'), findsOneWidget);
    await tester.tapLabel('换绑邮箱');
    await tester.fill(0, secret);
    await tester.tapLabel('发送旧邮箱验证码');
    await tester.fill(1, '123456');
    await tester.fill(2, 'new@example.org');
    await tester.tapLabel('发送新邮箱验证码');
    expect(find.textContaining('秒后重发'), findsNWidgets(2));
    await tester.fill(3, '654321');
    await tester.tapLabel('保存修改');
    expect(fake.changed, (
      password: secret,
      oldCode: '123456',
      email: 'new@example.org',
      newCode: '654321',
    ));
    await tester.tapLabel('修改密码');
    await tester.fill(0, secret);
    await tester.fill(1, 'updatedSecret');
    await tester.fill(2, 'updatedSecret');
    await tester.tapLabel('保存修改');
    expect(find.text('请重新登录'), findsOneWidget);
    expect(find.text('去登录'), findsOneWidget);
  });
  testWidgets('验证码框系统自动填充 oneTimeCode 且只收 6 位数字', (tester) async {
    final fake = FakeAuth();
    await tester.open('/login', fake);
    await tester.tapLabel('验证码登录');
    final field = tester.widget<TextField>(
      find.descendant(
        of: find.byType(TextFormField).at(1),
        matching: find.byType(TextField),
      ),
    );
    expect(field.autofillHints, contains(AutofillHints.oneTimeCode));
    expect(field.keyboardType, TextInputType.number);
    await tester.fill(1, '12 34-5678');
    expect(find.text('123456'), findsOneWidget);
    // 键盘不缩放整页（iOS 收起撕裂修复）
    expect(
      tester
          .widget<Scaffold>(find.byType(Scaffold).last)
          .resizeToAvoidBottomInset,
      isFalse,
    );
  });
  for (final all in [true, false]) {
    testWidgets('退出确认 allDevices=$all', (tester) async {
      final fake = FakeAuth()..current = student;
      await tester.open('/account', fake);
      await tester.tapLabel(all ? '退出所有设备' : '退出登录');
      expect(fake.all, isNull);
      await tester.tapLabel('确认退出');
      expect(fake.all, all);
      expect(find.text('已退出'), findsOneWidget);
    });
  }
}
