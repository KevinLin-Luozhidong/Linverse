import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/auth/login_page.dart';
import 'package:linverse_app/platform/clipboard_overlay.dart';
import 'package:linverse_app/platform/native_auth_web.dart';
import 'package:linverse_app/theme/app_theme.dart';
import 'package:web/web.dart' as web;

void persistentAuthCases() {
  group('persistent visible native auth', () {
    late PersistentAuthForm bridge;
    late Map<String, TextEditingValue> values;
    late JSFunction originalReader;
    late List<String?> focus;
    var reads = 0;
    var submitted = 0;

    web.HTMLInputElement control(String key) =>
        web.document.getElementById('linverse-auth-browser-case-$key')!
            as web.HTMLInputElement;

    List<ClipboardAutofillField> fields({
      bool code = false,
      bool revealed = false,
      String passwordHint = AutofillHints.password,
    }) => [
      ClipboardAutofillField(
        key: 'identifier',
        hint: AutofillHints.username,
        label: '邮箱或用户名',
        value: values['identifier']!,
        bounds: const Rect.fromLTWH(40, 100, 260, 24),
        onChanged: (value) => values['identifier'] = value,
      ),
      ClipboardAutofillField(
        key: code ? 'code' : 'password',
        hint: code ? AutofillHints.oneTimeCode : passwordHint,
        label: code ? '验证码' : '密码',
        obscure: !code && !revealed,
        isLast: true,
        value: values[code ? 'code' : 'password']!,
        bounds: const Rect.fromLTWH(40, 180, 220, 24),
        onChanged: (value) => values[code ? 'code' : 'password'] = value,
        onSubmit: () => submitted++,
      ),
    ];

    void sync({
      bool code = false,
      bool revealed = false,
      String passwordHint = AutofillHints.password,
    }) => bridge.sync(
      fields(code: code, revealed: revealed, passwordHint: passwordHint),
      ink: '#0f1b2d',
      placeholder: '#8fa0ba',
      enabled: true,
    );

    setUp(() {
      reads = submitted = 0;
      values = {
        for (final key in ['identifier', 'password', 'code'])
          key: const TextEditingValue(),
      };
      focus = [];
      originalReader = web.window.navigator.clipboard.getProperty<JSFunction>(
        'readText'.toJS,
      );
      web.window.navigator.clipboard.setProperty(
        'readText'.toJS,
        (() {
          reads++;
          return Future.value('must not read'.toJS).toJS;
        }).toJS,
      );
      bridge = PersistentAuthForm('browser-case', focus.add);
      sync();
    });

    tearDown(() {
      bridge.dispose();
      web.window.navigator.clipboard.setProperty(
        'readText'.toJS,
        originalReader,
      );
    });

    test(
      'before tap: visible stable labeled inputs; no focus stealing or reads',
      () {
        final identifier = control('identifier');
        expect(identifier.form!.id, 'linverse-auth-browser-case');
        expect(web.document.activeElement, isNot(identifier));
        expect(identifier.tabIndex, 0);
        expect(identifier.name, 'identifier');
        expect(identifier.type, 'text');
        expect(identifier.autocomplete, 'username');
        expect(control('password').type, 'password');
        expect(control('password').autocomplete, 'current-password');
        expect(
          identifier.form!
              .querySelector('label[for="${identifier.id}"]')!
              .textContent,
          '邮箱或用户名',
        );
        expect(identifier.style.color, isNot('transparent'));
        expect(identifier.style.caretColor, isNot('transparent'));
        expect(identifier.style.opacity, '1');
        expect(identifier.placeholder, '邮箱或用户名');
        expect(identifier.getBoundingClientRect().left, 40);
        expect(identifier.getBoundingClientRect().width, 260);
        expect(reads, 0);
      },
    );

    test(
      'first and repeated touch/long press/paste leave browser defaults intact',
      () async {
        final identifier = control('identifier');
        identifier.focus();
        for (final type in [
          'pointerdown',
          'pointerup',
          'touchstart',
          'touchend',
          'contextmenu',
          'paste',
        ]) {
          final event = web.Event(
            type,
            web.EventInit(cancelable: true, bubbles: true),
          );
          identifier.dispatchEvent(event);
          expect(event.defaultPrevented, isFalse, reason: type);
        }
        await Future<void>.delayed(Duration.zero);
        expect(web.document.activeElement, identifier);
        expect(reads, 0);
        expect(focus.last, 'identifier');
        expect(bridge.selectionWrites, 0);
      },
    );

    test('one AutoFill event flushes both fields; subsequent sync cannot roll back', () {
      control('identifier').value = 'student@example.org';
      control('password').value = 'saved-password';
      control('password')
          .dispatchEvent(web.Event('change', web.EventInit(bubbles: true)));
      expect(values['identifier']!.text, 'student@example.org');
      expect(values['password']!.text, 'saved-password');
      sync();
      expect(control('identifier').value, 'student@example.org');
      expect(control('password').value, 'saved-password');
      expect(reads, 0);
    });

    test('silent paired autofill observed on sync never overwrites with stale snapshot', () {
      control('identifier').value = 'pair@example.org';
      control('password').value = 'pair-password';
      sync();
      expect(values['identifier']!.text, 'pair@example.org');
      expect(values['password']!.text, 'pair-password');
      expect(control('password').value, 'pair-password');
      sync();
      expect(control('identifier').value, 'pair@example.org');
    });

    test('code AutoFill/paste strips separators and keeps only six digits', () {
      sync(code: true);
      final input = control('code');
      expect(input.autocomplete, 'one-time-code');
      expect(input.inputMode, 'numeric');
      for (final text in ['12 34-56', '1-2 3x4\n56789']) {
        input.value = text;
        input.setSelectionRange(text.length, text.length);
        input.dispatchEvent(web.Event('input', web.EventInit(bubbles: true)));
        expect(input.value, '123456');
        expect(values['code']!.text, '123456');
      }
      expect(control('password').disabled, isTrue);
      expect(control('password').value, isEmpty);
    });

    test(
      'same snapshot across 120 frames has zero DOM mutations/selection writes',
      () async {
        values['identifier'] = const TextEditingValue(
          text: 'example',
          selection: TextSelection.collapsed(offset: 3),
        );
        sync();
        control('identifier').focus();
        control('identifier').setSelectionRange(2, 5, 'backward');
        web.document.dispatchEvent(web.Event('selectionchange'));
        final writes = bridge.domWrites;
        final selections = bridge.selectionWrites;
        var mutations = 0;
        final observer = web.MutationObserver(
          ((JSArray<web.MutationRecord> records, web.MutationObserver _) {
            mutations += records.length;
          }).toJS,
        );
        observer.observe(
          bridge.form,
          web.MutationObserverInit(
            subtree: true,
            attributes: true,
            childList: true,
            characterData: true,
          ),
        );
        for (var frame = 0; frame < 120; frame++) {
          sync();
        }
        await Future<void>.delayed(Duration.zero);
        observer.disconnect();
        expect(bridge.domWrites, writes);
        expect(bridge.selectionWrites, selections);
        expect(mutations, 0);
        expect(control('identifier').selectionDirection, 'backward');
        expect(control('identifier').selectionStart, 2);
      },
    );

    test('dispose/reopen retains exact form/input nodes and identity, clears secrets', () {
      final input = control('password');
      final form = input.form!;
      input.value = 'secret';
      bridge.dispose();
      expect(form.isConnected, isTrue);
      expect(input.value, isEmpty);
      expect(input.disabled, isTrue);
      expect(input.style.display, 'none');
      values.updateAll((_, _) => const TextEditingValue());
      bridge = PersistentAuthForm('browser-case', focus.add);
      sync();
      expect(control('password'), input);
      expect(control('password').form, form);
      expect(form.querySelectorAll('label[for="${input.id}"]').length, 1);
      expect(web.document.activeElement, isNot(input));
    });

    test('password reveal and new-password use same input; enter navigates natively', () {
      final input = control('password');
      sync(revealed: true);
      expect(input.type, 'text');
      sync(passwordHint: AutofillHints.newPassword);
      expect(control('password'), input);
      expect(input.type, 'password');
      expect(input.autocomplete, 'new-password');
      control('identifier').dispatchEvent(
        web.KeyboardEvent(
          'keydown',
          web.KeyboardEventInit(key: 'Enter', bubbles: true),
        ),
      );
      expect(web.document.activeElement, input);
      input.dispatchEvent(
        web.KeyboardEvent(
          'keydown',
          web.KeyboardEventInit(key: 'Enter', bubbles: true),
        ),
      );
      expect(submitted, 1);
    });
  });

  testWidgets(
    'iOS auth visible native fields precede focus; Flutter opens no editor',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.light, home: const LoginPage()),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      final identifier =
          web.document.getElementById('linverse-auth-login-identifier')!
              as web.HTMLInputElement;
      final password =
          web.document.getElementById('linverse-auth-login-password')!
              as web.HTMLInputElement;
      expect(identifier.disabled, isFalse);
      expect(identifier.form, password.form);
      for (final editable in tester.widgetList<EditableText>(
        find.byType(EditableText),
      )) {
        expect(editable.readOnly, isTrue);
        expect(editable.autofillHints, isNull);
        expect(editable.focusNode.canRequestFocus, isFalse);
      }
      identifier.focus();
      identifier.value = 'student@example.org';
      password.value = 'saved-password';
      identifier.dispatchEvent(
        web.Event('input', web.EventInit(bubbles: true)),
      );
      await tester.pump();
      final editors = tester
          .widgetList<EditableText>(find.byType(EditableText))
          .toList();
      expect(editors[0].controller.text, 'student@example.org');
      expect(editors[1].controller.text, 'saved-password');
      expect(web.document.activeElement, identifier);
      expect(
        web.document.querySelector('flutter-view input, flutter-view textarea'),
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      expect(identifier.form!.isConnected, isTrue);
      expect(password.value, isEmpty);
    },
  );
}
