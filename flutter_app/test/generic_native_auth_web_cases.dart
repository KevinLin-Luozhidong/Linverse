import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/platform/clipboard_overlay.dart';
import 'package:linverse_app/platform/native_auth_web.dart';
import 'package:web/web.dart' as web;

void genericNativeAuthCases() {
  group('generic persistent native inputs', () {
    late PersistentAuthForm bridge;
    late Map<String, TextEditingValue> values;
    late List<TextEditingValue> changes;
    var submitted = 0;

    web.Element control(String key) =>
        web.document.getElementById('linverse-auth-generic-case-$key')!;

    List<ClipboardAutofillField> fields({bool readOnly = false}) => [
      ClipboardAutofillField(
        key: 'message',
        hint: AutofillHints.nickname,
        label: '消息',
        placeholder: '写点什么',
        value: values['message']!,
        multiline: true,
        inputMode: 'text',
        enterKeyHint: 'enter',
        lang: 'zh-CN',
        textAlign: 'center',
        fontSize: 18,
        lineHeight: 24,
        opacity: .7,
        paddingLeft: 3,
        paddingRight: 5,
        paddingTop: 7,
        paddingBottom: 9,
        autocapitalize: 'sentences',
        autocorrect: true,
        spellcheck: true,
        readOnly: readOnly,
        bounds: const Rect.fromLTWH(40, 80, 280, 72),
        onChanged: changes.add,
        onSubmit: () => submitted++,
      ),
      ClipboardAutofillField(
        key: 'search',
        hint: AutofillHints.url,
        label: '搜索',
        value: values['search']!,
        nativeType: 'search',
        autocompleteOverride: 'off',
        bounds: const Rect.fromLTWH(40, 180, 280, 24),
        onChanged: changes.add,
      ),
      ClipboardAutofillField(
        key: 'password',
        hint: AutofillHints.password,
        label: '密码',
        value: values['password']!,
        obscure: true,
        autocompleteOverride: 'off',
        isLast: true,
        bounds: const Rect.fromLTWH(40, 230, 280, 24),
        onChanged: changes.add,
        onSubmit: () => submitted++,
      ),
    ];

    void sync({bool readOnly = false}) => bridge.sync(
      fields(readOnly: readOnly),
      ink: '#0f1b2d',
      placeholder: '#8fa0ba',
      enabled: true,
    );

    setUp(() {
      values = {
        for (final key in ['message', 'search', 'password'])
          key: const TextEditingValue(),
      };
      changes = [];
      submitted = 0;
      bridge = PersistentAuthForm(
        'generic-case',
        (_) {},
        formAutocomplete: 'off',
        blurOnOutsideTap: false,
      );
      sync();
    });

    tearDown(() => bridge.dispose());

    test('textarea and input attributes stay stable and correctly typed', () {
      final message = control('message') as web.HTMLTextAreaElement;
      final search = control('search') as web.HTMLInputElement;
      final password = control('password') as web.HTMLInputElement;
      expect(message.form!.id, 'linverse-auth-generic-case');
      expect(message.name, 'message');
      expect(message.autocomplete, 'nickname');
      expect(message.inputMode, 'text');
      expect(message.enterKeyHint, 'enter');
      expect(message.placeholder, '写点什么');
      expect(message.getAttribute('type'), isNull);
      expect(message.getAttribute('aria-label'), '消息');
      expect(message.getAttribute('lang'), 'zh-CN');
      expect(message.style.padding, contains('7px'));
      expect(message.style.textAlign, 'center');
      expect(message.style.fontSize, '18px');
      expect(message.style.lineHeight, '24px');
      expect(message.style.opacity, '0.7');
      expect(search.type, 'search');
      expect(search.autocomplete, 'off');
      expect(password.type, 'password');
      expect(password.autocomplete, 'off');
      expect(message.form!.autocomplete, 'off');
    });

    test('multiline Enter remains native while submitOnEnter intercepts', () {
      final message = control('message') as web.HTMLTextAreaElement;
      final normal = web.KeyboardEvent(
        'keydown',
        web.KeyboardEventInit(key: 'Enter', bubbles: true, cancelable: true),
      );
      message.dispatchEvent(normal);
      expect(normal.defaultPrevented, isFalse);

      bridge.sync(
        [
          ClipboardAutofillField(
            key: 'message',
            hint: AutofillHints.nickname,
            label: '消息',
            value: values['message']!,
            multiline: true,
            submitOnEnter: true,
            isLast: true,
            bounds: const Rect.fromLTWH(40, 80, 280, 72),
            onChanged: changes.add,
            onSubmit: () => submitted++,
          ),
        ],
        ink: '#0f1b2d',
        placeholder: '#8fa0ba',
        enabled: true,
      );
      final submit = web.KeyboardEvent(
        'keydown',
        web.KeyboardEventInit(key: 'Enter', bubbles: true, cancelable: true),
      );
      message.dispatchEvent(submit);
      expect(submit.defaultPrevented, isTrue);
      expect(submitted, 1);
    });

    test(
      'native input writes value and backward selection back to Flutter',
      () {
        final search = control('search') as web.HTMLInputElement;
        search.value = 'native value';
        search.setSelectionRange(3, 9, 'backward');
        search.dispatchEvent(web.Event('input', web.EventInit(bubbles: true)));
        expect(changes.last.text, 'native value');
        expect(
          changes.last.selection,
          const TextSelection(baseOffset: 9, extentOffset: 3),
        );

        values['search'] = const TextEditingValue(
          text: 'programmatic',
          selection: TextSelection.collapsed(offset: 4),
        );
        sync();
        expect(search.value, 'programmatic');
        expect(search.selectionStart, 4);
        expect(search.selectionEnd, 4);
      },
    );

    test('empty sync hides controls and readOnly is reflected', () {
      bridge.sync(
        const [],
        ink: '#0f1b2d',
        placeholder: '#8fa0ba',
        enabled: true,
      );
      final message = control('message') as web.HTMLTextAreaElement;
      expect(message.style.display, 'none');
      expect(message.disabled, isTrue);
      sync(readOnly: true);
      expect(message.readOnly, isTrue);
      expect(message.hasAttribute('readonly'), isTrue);
    });

    test(
      'outside pointerdown does not blur when disabled by constructor option',
      () {
        final search = control('search') as web.HTMLInputElement;
        search.focus();
        web.document.body!.dispatchEvent(
          web.Event(
            'pointerdown',
            web.EventInit(bubbles: true, cancelable: true),
          ),
        );
        expect(web.document.activeElement, search);
      },
    );

    test('single line Enter advances then submits', () {
      final search = control('search') as web.HTMLInputElement;
      final password = control('password') as web.HTMLInputElement;
      search.dispatchEvent(
        web.KeyboardEvent(
          'keydown',
          web.KeyboardEventInit(key: 'Enter', bubbles: true, cancelable: true),
        ),
      );
      expect(web.document.activeElement, password);
      password.dispatchEvent(
        web.KeyboardEvent(
          'keydown',
          web.KeyboardEventInit(key: 'Enter', bubbles: true, cancelable: true),
        ),
      );
      expect(submitted, 1);
    });
  });
}
