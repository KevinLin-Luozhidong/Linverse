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

class FakeClipboardOverlay implements ClipboardOverlay {
  FakeClipboardOverlay(this.onPaste, this.onDismiss);
  final VoidCallback onPaste;
  final VoidCallback onDismiss;
  Rect? caret;
  Size? viewSize;
  bool disposed = false;
  String? activeKey;
  List<ClipboardAutofillField> fields = [];

  @override
  void configureAutofill(
    String activeKey,
    List<ClipboardAutofillField> fields,
  ) {
    this.activeKey = activeKey;
    this.fields = fields;
  }

  @override
  void update(Rect caret, Size viewSize) {
    expect(disposed, isFalse);
    this.caret = caret;
    this.viewSize = viewSize;
  }

  @override
  void dispose() => disposed = true;
}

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
  test('认证字段的 HTML autocomplete 映射不使用 Flutter camelCase token', () {
    expect(
      [
        AutofillHints.email,
        AutofillHints.username,
        AutofillHints.newUsername,
        AutofillHints.nickname,
        AutofillHints.password,
        AutofillHints.newPassword,
        AutofillHints.oneTimeCode,
        'unsupported',
      ].map(clipboardAutocomplete),
      [
        'email',
        'username',
        'username',
        'nickname',
        'current-password',
        'new-password',
        'one-time-code',
        'off',
      ],
    );
  });

  test('同表单密码配对邮箱作为 username，换绑新邮箱不覆盖当前账号语义', () {
    ClipboardAutofillField field(String key, String hint) =>
        ClipboardAutofillField(
          key: key,
          hint: hint,
          label: key,
          value: const TextEditingValue(),
          onChanged: (_) {},
        );
    final email = field('email', AutofillHints.email);
    final password = field('password', AutofillHints.password);
    final newPassword = field('newPassword', AutofillHints.newPassword);
    final account = field('accountIdentity', AutofillHints.username);
    expect(email.autocompleteFor([email]), 'email');
    expect(email.autocompleteFor([email, password]), 'username');
    expect(email.autocompleteFor([email, newPassword]), 'username');
    expect(email.autocompleteFor([email, password, account]), 'email');
    expect(password.autocompleteFor([email, password]), 'current-password');
  });

  List<FakeClipboardOverlay> watchAutofill(WidgetTester tester) {
    final overlays = <FakeClipboardOverlay>[];
    debugClipboardOverlay = (onPaste, onDismiss) {
      final overlay = FakeClipboardOverlay(onPaste, onDismiss);
      overlays.add(overlay);
      return overlay;
    };
    addTearDown(() => debugClipboardOverlay = null);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetDevicePixelRatio);
    return overlays;
  }

  void autofill(FakeClipboardOverlay overlay, String key, String text) {
    overlay.fields
        .firstWhere((field) => field.key == key)
        .onChanged(
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          ),
        );
  }

  for (final index in [0, 1]) {
    testWidgets('iOS 配对自动填充：聚焦登录字段 $index 同步另一 controller，不抢焦点', (
      tester,
    ) async {
      final overlays = watchAutofill(tester);
      var reads = 0;
      debugOverlayClipboardReader = () async {
        reads++;
        return 'XY';
      };
      addTearDown(() => debugOverlayClipboardReader = null);
      final repository = FakeAuth();
      await tester.open('/login', repository);
      await tester.tap(find.byType(TextFormField).at(index));
      await tester.settle();
      expect(reads, 0);
      expect(overlays, isEmpty);
      await tester.keyboardInset(336);
      final overlay = overlays.last;
      expect(overlay.activeKey, index == 0 ? 'identifier' : 'password');
      expect(overlay.fields.map((field) => field.autocomplete), [
        'username',
        'current-password',
      ]);
      autofill(overlay, 'identifier', address);
      autofill(overlay, 'password', secret);
      await tester.settle();
      final editables = tester
          .widgetList<EditableText>(find.byType(EditableText))
          .toList();
      expect(editables[0].controller.text, address);
      expect(editables[1].controller.text, secret);
      expect(editables[index].focusNode.hasFocus, isTrue);
      expect(editables[1 - index].focusNode.hasFocus, isFalse);
      expect(reads, 0);
      expect(overlays.last.disposed, isFalse);
      await tester.tapLabel('登录');
      expect(repository.login?.identifier, address);
      expect(repository.login?.password, secret);
      expect(overlay.disposed, isTrue);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  testWidgets('iOS 注册各步骤自动填充邮箱、新密码、验证码、用户名和昵称', (tester) async {
    final overlays = watchAutofill(tester);
    final repository = FakeAuth();
    await tester.open('/register', repository);
    await tester.tap(find.byType(TextFormField).first);
    await tester.keyboardInset(336);
    expect(overlays.last.fields.map((field) => field.autocomplete), [
      'email',
      'new-password',
      'new-password',
    ]);
    for (final entry in {
      'email': address,
      'newPassword': secret,
      'confirm': secret,
    }.entries) {
      autofill(overlays.last, entry.key, entry.value);
    }
    await tester.settle();
    await tester.tapLabel('发送验证码');
    expect(repository.registrations, 1);
    await tester.tap(find.byType(TextFormField).first);
    await tester.keyboardInset(336);
    expect(overlays.last.fields.single.autocomplete, 'one-time-code');
    autofill(overlays.last, 'code', '01 2-3a4567');
    await tester.settle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).first)
          .controller
          .text,
      '012345',
    );
    await tester.tapLabel('下一步');
    await tester.tap(find.byType(TextFormField).first);
    await tester.keyboardInset(336);
    expect(overlays.last.fields.map((field) => field.autocomplete), [
      'username',
      'nickname',
    ]);
    autofill(overlays.last, 'username', 'student2');
    autofill(overlays.last, 'nickname', 'Learner');
    await tester.settle();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).last)
          .controller
          .text,
      'Learner',
    );
    await tester.tapLabel('完成注册');
    expect(find.text('注册成功'), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('iOS 找回新密码携带账号语义，自动填充值经过验证码 formatter', (tester) async {
    final overlays = watchAutofill(tester);
    final repository = FakeAuth();
    await tester.open('/recover', repository);
    await tester.fill(0, address);
    await tester.tapLabel('发送验证码');
    await tester.tap(find.byType(TextFormField).first);
    await tester.keyboardInset(336);
    expect(overlays.last.fields.last.key, 'accountIdentity');
    expect(overlays.last.fields.last.value.text, address);
    for (final entry in {
      'code': '12a34-567',
      'newPassword': secret,
      'confirm': secret,
    }.entries) {
      autofill(overlays.last, entry.key, entry.value);
    }
    await tester.settle();
    await tester.tapLabel('重置密码');
    expect(repository.reset, (
      email: address,
      code: '123456',
      password: secret,
    ));
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  for (final action in ['修改密码', '修改用户名', '换绑邮箱']) {
    testWidgets('iOS 账号安全 $action 字段语义和自动填充同步', (tester) async {
      final overlays = watchAutofill(tester);
      await tester.open('/account', FakeAuth()..current = student);
      await tester.tapLabel(action);
      await tester.tap(find.byType(TextFormField).first);
      await tester.keyboardInset(336);
      final overlay = overlays.last;
      expect(overlay.fields.last.autocomplete, 'username');
      expect(overlay.fields.last.value.text, address);
      final values = switch (action) {
        '修改密码' => {
          'password': secret,
          'newPassword': 'updatedSecret',
          'confirm': 'updatedSecret',
        },
        '修改用户名' => {'username': 'student2', 'password': secret},
        _ => {
          'password': secret,
          'oldCode': '12-34567',
          'email': 'new@example.org',
          'code': '65a43210',
        },
      };
      for (final entry in values.entries) {
        autofill(overlay, entry.key, entry.value);
      }
      await tester.settle();
      for (final field in overlays.last.fields.where(
        (field) => field.key != 'accountIdentity',
      )) {
        expect(field.value.text, switch (field.key) {
          'oldCode' => '123456',
          'code' => '654321',
          _ => values[field.key],
        });
      }
      await tester.keyboardInset(0);
      expect(overlay.disposed, isTrue);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  testWidgets('iOS 过期自动填充回调无效，且自动填充使在途粘贴失效', (tester) async {
    final overlays = watchAutofill(tester);
    final pending = Completer<String?>();
    debugOverlayClipboardReader = () => pending.future;
    addTearDown(() => debugOverlayClipboardReader = null);
    await tester.open('/login', FakeAuth());
    await tester.tap(find.byType(TextFormField).first);
    await tester.keyboardInset(336);
    final overlay = overlays.last;
    overlay.onPaste();
    autofill(overlay, 'identifier', address);
    pending.complete('stale');
    await tester.settle();
    final controller = tester
        .widget<EditableText>(find.byType(EditableText).first)
        .controller;
    expect(controller.text, address);
    await tester.keyboardInset(0);
    expect(overlay.disposed, isTrue);
    await tester.tap(find.byType(TextFormField).first);
    await tester.keyboardInset(336);
    expect(overlays.last, isNot(same(overlay)));
    autofill(overlay, 'identifier', 'stale callback');
    await tester.settle();
    expect(controller.text, address);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  for (final codeLogin in [false, true]) {
    testWidgets('iOS Web ${codeLogin ? '验证码' : '邮箱'}覆盖层稳定后才出现，同步读取且不重入', (
      tester,
    ) async {
      final overlays = <FakeClipboardOverlay>[];
      final pending = Completer<String?>();
      var reads = 0;
      var inGesture = false;
      debugClipboardOverlay = (onPaste, onDismiss) {
        final overlay = FakeClipboardOverlay(onPaste, onDismiss);
        overlays.add(overlay);
        return overlay;
      };
      debugOverlayClipboardReader = () {
        expect(inGesture, isTrue);
        reads++;
        return pending.future;
      };
      addTearDown(() {
        debugClipboardOverlay = null;
        debugOverlayClipboardReader = null;
      });
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.open('/login', FakeAuth());
      if (codeLogin) await tester.tapLabel('验证码登录');
      final index = codeLogin ? 1 : 0;
      final field = find.byType(TextFormField).at(index);
      expect(overlays, isEmpty);
      await tester.tap(field);
      await tester.settle();
      expect(reads, 0);
      expect(overlays, isEmpty);
      await tester.keyboardInset(159);
      expect(overlays, isEmpty);
      tester.view.viewInsets = const FakeViewPadding(bottom: 336);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 179));
      expect(overlays, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.settle();
      final overlay = overlays.last;
      expect(overlay.disposed, isFalse);
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText).at(index),
      );
      void expectAligned() {
        final render = editable.renderEditable;
        final caret = MatrixUtils.transformRect(
          render.getTransformTo(null),
          render.getLocalRectForCaret(
            editable.textEditingValue.selection.extent,
          ),
        );
        expect(overlays.last.caret, caret);
        expect(
          overlays.last.viewSize,
          tester.view.physicalSize / tester.view.devicePixelRatio,
        );
        final bounds = clipboardOverlayBounds(caret);
        expect(bounds.center, caret.center);
        expect(bounds.size, const Size.square(44));
      }

      expectAligned();
      await tester.tap(field);
      await tester.settle();
      expect(reads, 0);
      expectAligned();
      inGesture = true;
      overlays.last.onPaste();
      expect(reads, 1);
      overlays.last.onPaste();
      expect(reads, 1);
      inGesture = false;
      pending.complete(codeLogin ? '01 2-3a4567' : address);
      await tester.settle();
      expect(editable.textEditingValue.text, codeLogin ? '012345' : address);
      expect(editable.widget.focusNode.hasFocus, isTrue);
      expect(find.text('Paste'), findsNothing);
      expectAligned();
      editable.widget.controller.selection = const TextSelection.collapsed(
        offset: 2,
      );
      await tester.settle();
      expectAligned();
      final before = overlays.last.caret;
      final position = Scrollable.of(
        tester.element(field),
        axis: Axis.vertical,
      ).position;
      position.jumpTo(
        (position.pixels > position.minScrollExtent + 20
                ? position.pixels - 20
                : position.pixels + 20)
            .clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      await tester.settle();
      expectAligned();
      expect(overlays.last.caret, isNot(before));
      final live = overlays.last;
      editable.widget.focusNode.unfocus();
      await tester.pump();
      expect(live.disposed, isTrue);
      await tester.showKeyboard(field);
      await tester.settle();
      final beforeHide = overlays.last;
      await tester.keyboardInset(0);
      expect(beforeHide.disposed, isTrue);
      final count = overlays.length;
      await tester.settle();
      expect(overlays.length, count);
      expect(reads, 1);
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  for (final invalidate in [
    'text',
    'focus',
    'keyboard',
    'tab',
    'dispose',
    'dom',
    'background',
    'busy',
  ]) {
    testWidgets('iOS Web 覆盖层读取中 $invalidate 作废，过期结果不插入', (tester) async {
      final overlays = <FakeClipboardOverlay>[];
      final pending = Completer<String?>();
      debugClipboardOverlay = (onPaste, onDismiss) {
        final overlay = FakeClipboardOverlay(onPaste, onDismiss);
        overlays.add(overlay);
        return overlay;
      };
      var reads = 0;
      debugOverlayClipboardReader = () {
        reads++;
        return pending.future;
      };
      addTearDown(() {
        debugClipboardOverlay = null;
        debugOverlayClipboardReader = null;
      });
      addTearDown(tester.view.resetViewInsets);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = FakeAuth();
      await tester.open('/login', repository);
      if (invalidate == 'busy') await tester.tapLabel('验证码登录');
      final field = find.byType(TextFormField).first;
      await tester.tap(field);
      await tester.keyboardInset(336);
      final editable = tester.widget<EditableText>(
        find.byType(EditableText).first,
      );
      if (invalidate == 'busy') {
        await tester.enterText(field, address);
        await tester.settle();
      }
      final overlay = overlays.last;
      expect(overlay.disposed, isFalse);
      expect(reads, 0);
      overlay.onPaste();
      expect(reads, 1);
      switch (invalidate) {
        case 'text':
          editable.controller.text = 'new';
          editable.controller.clear();
        case 'focus':
          editable.focusNode.unfocus();
          await tester.pump();
        case 'keyboard':
          await tester.keyboardInset(0);
        case 'tab':
          await tester.tapLabel('验证码登录');
        case 'dispose':
          await tester.pumpWidget(const SizedBox());
        case 'dom':
          overlay.onDismiss();
        case 'background':
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        case 'busy':
          repository.pending = Completer<void>();
          await tester.tapLabel('发送验证码');
      }
      if (invalidate != 'text') {
        autofill(overlay, overlay.activeKey!, 'stale autofill');
      }
      if (invalidate == 'busy') {
        expect(repository.sends, 1);
        expect(repository.pending!.isCompleted, isFalse);
        expect(tester.widget<TextFormField>(field).enabled, isFalse);
        expect(overlay.disposed, isTrue);
        expect(reads, 1);
      }
      pending.complete(address);
      await tester.settle();
      if (invalidate != 'dispose') {
        expect(
          editable.controller.text,
          invalidate == 'busy' ? address : isEmpty,
        );
      }
      if (invalidate != 'text') expect(overlay.disposed, isTrue);
      if (invalidate != 'text') {
        overlay.onPaste();
        expect(reads, 1);
      }
      if (invalidate == 'busy') {
        repository.pending!.complete();
        await tester.settle();
        await tester.pump(const Duration(seconds: 60));
      }
      if (invalidate == 'background') {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.settle();
      }
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  testWidgets('iOS Web 长邮箱输入滚入光标后覆盖层仍可粘贴', (tester) async {
    final overlays = <FakeClipboardOverlay>[];
    debugClipboardOverlay = (onPaste, onDismiss) {
      final overlay = FakeClipboardOverlay(onPaste, onDismiss);
      overlays.add(overlay);
      return overlay;
    };
    var reads = 0;
    debugOverlayClipboardReader = () {
      reads++;
      return Future.value('XY');
    };
    addTearDown(() {
      debugClipboardOverlay = null;
      debugOverlayClipboardReader = null;
    });
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.open('/login', FakeAuth());
    await tester.tapLabel('验证码登录');
    final field = find.byType(TextFormField).first;
    await tester.tap(field);
    await tester.keyboardInset(336);
    final longAddress = '${List.filled(8, 'student').join()}@example.org';
    await tester.enterText(field, longAddress);
    await tester.settle();
    final editable = tester.state<EditableTextState>(
      find.byType(EditableText).first,
    );
    final render = editable.renderEditable;
    final localCaret = render.getLocalRectForCaret(
      editable.textEditingValue.selection.extent,
    );
    expect(render.offset.pixels, greaterThan(0));
    expect(render.paintBounds.contains(localCaret.center), isTrue);
    expect(
      editable.textEditingValue.selection,
      TextSelection.collapsed(offset: longAddress.length),
    );
    final overlay = overlays.last;
    expect(overlay.disposed, isFalse);
    expect(
      overlay.caret,
      MatrixUtils.transformRect(render.getTransformTo(null), localCaret),
    );
    expect(reads, 0);
    overlay.onPaste();
    expect(reads, 1);
    await tester.settle();
    expect(editable.textEditingValue.text, '${longAddress}XY');
    expect(
      editable.textEditingValue.selection,
      TextSelection.collapsed(offset: longAddress.length + 2),
    );
    expect(editable.widget.focusNode.hasFocus, isTrue);
    expect(overlays.last.disposed, isFalse);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('iOS Web 密码覆盖层拒绝和空值后可重试，非空插入与选区替换', (tester) async {
    FakeClipboardOverlay? overlay;
    debugClipboardOverlay = (onPaste, onDismiss) =>
        overlay = FakeClipboardOverlay(onPaste, onDismiss);
    var reads = 0;
    debugOverlayClipboardReader = () {
      reads++;
      if (reads == 1) return Future.error(PlatformException(code: 'denied'));
      return Future.value(reads == 2 ? '' : 'XY');
    };
    addTearDown(() {
      debugClipboardOverlay = null;
      debugOverlayClipboardReader = null;
    });
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.open('/login', FakeAuth());
    final field = find.byType(TextFormField).at(1);
    await tester.tap(field);
    await tester.keyboardInset(336);
    final editable = tester.widget<EditableText>(
      find.byType(EditableText).at(1),
    );
    editable.controller.value = const TextEditingValue(
      text: 'abcd',
      selection: TextSelection.collapsed(offset: 2),
    );
    await tester.settle();
    for (var attempt = 0; attempt < 2; attempt++) {
      overlay!.onPaste();
      await tester.settle();
      expect(editable.controller.text, 'abcd');
      expect(overlay!.disposed, isFalse);
    }
    overlay!.onPaste();
    await tester.settle();
    expect(editable.controller.text, 'abXYcd');
    expect(
      editable.controller.selection,
      const TextSelection.collapsed(offset: 4),
    );
    editable.controller.selection = const TextSelection(
      baseOffset: 4,
      extentOffset: 1,
    );
    await tester.settle();
    overlay!.onPaste();
    await tester.settle();
    expect(reads, 4);
    expect(editable.controller.text, 'aXYcd');
    expect(
      editable.controller.selection,
      const TextSelection.collapsed(offset: 3),
    );
    expect(editable.obscureText, isTrue);
    expect(editable.focusNode.hasFocus, isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets('Android 不启用 DOM 覆盖层', (tester) async {
    debugClipboardOverlay = (_, _) => throw StateError('Android overlay');
    addTearDown(() => debugClipboardOverlay = null);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.open('/login', FakeAuth());
    await tester.tap(find.byType(TextFormField).first);
    await tester.keyboardInset(336);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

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
    debugClipboardOverlay = (_, _) =>
        throw StateError('Desktop must not create a clipboard overlay');
    addTearDown(() => debugClipboardOverlay = null);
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
      expect(events, ['read']);
      await tester.tap(field);
      await tester.settle();
      expect(reads, 1);
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
      pending.complete(address);
      await tester.settle();
      expect(events, ['read']);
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
    testWidgets(denied ? '系统粘贴失败不改输入' : '系统粘贴取消返回空值不改输入', (tester) async {
      final events = <String>[];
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
      expect(events, ['read']);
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
