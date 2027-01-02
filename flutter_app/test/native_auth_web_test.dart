@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/platform/clipboard_anchor_web.dart' as native;
import 'package:linverse_app/platform/clipboard_overlay.dart';
import 'package:web/web.dart' as web;

import 'persistent_auth_web_cases.dart';
import 'generic_native_auth_web_cases.dart';

void main() {
  persistentAuthCases();
  genericNativeAuthCases();
  group('legacy caret overlay', legacyOverlayCases);
}

void legacyOverlayCases() {
  late web.HTMLElement view;
  late web.HTMLTextAreaElement editor;
  late ClipboardOverlay overlay;
  late List<TextEditingValue> identifiers;
  late List<TextEditingValue> passwords;
  late List<ClipboardAutofillField> fields;
  late JSFunction originalReadText;
  var reads = 0;
  var dismissals = 0;
  var submissions = 0;

  web.HTMLInputElement control(String key) =>
      web.document.querySelector(
            'form[id^="linverse-autofill-"] input[name="$key"]',
          )!
          as web.HTMLInputElement;

  setUp(() {
    reads = dismissals = submissions = 0;
    originalReadText = web.window.navigator.clipboard.getProperty<JSFunction>(
      'readText'.toJS,
    );
    web.window.navigator.clipboard.setProperty(
      'readText'.toJS,
      (() {
        reads++;
        return Future.value('unexpected clipboard read'.toJS).toJS;
      }).toJS,
    );
    identifiers = [];
    passwords = [];
    view = web.document.createElement('flutter-view') as web.HTMLElement;
    view.style.cssText =
        'position:fixed;left:0;top:0;width:390px;height:844px;';
    editor = web.HTMLTextAreaElement();
    view.appendChild(editor);
    web.document.body!.appendChild(view);
    editor.focus();
    overlay = native.createClipboardOverlay(() => reads++, () => dismissals++);
    fields = [
      ClipboardAutofillField(
        key: 'identifier',
        hint: AutofillHints.username,
        label: '邮箱或用户名',
        value: const TextEditingValue(
          selection: TextSelection.collapsed(offset: 0),
        ),
        bounds: const Rect.fromLTWH(40, 100, 260, 24),
        onChanged: identifiers.add,
      ),
      ClipboardAutofillField(
        key: 'password',
        hint: AutofillHints.password,
        label: '密码',
        obscure: true,
        isLast: true,
        value: const TextEditingValue(
          selection: TextSelection.collapsed(offset: 0),
        ),
        bounds: const Rect.fromLTWH(40, 180, 220, 24),
        onChanged: passwords.add,
        onSubmit: () => submissions++,
      ),
    ];
    overlay.configureAutofill('identifier', fields);
    overlay.update(const Rect.fromLTWH(40, 100, 1, 24), const Size(390, 844));
  });

  tearDown(() {
    overlay.dispose();
    view.remove();
    web.window.navigator.clipboard.setProperty(
      'readText'.toJS,
      originalReadText,
    );
  });

  test('首点交接原生焦点，再点/长按不吞默认事件，不读剪贴板', () async {
    final input = control('identifier');
    expect(web.document.activeElement, input);
    expect(identifiers, isEmpty);
    for (final type in [
      'pointerdown',
      'pointerup',
      'touchstart',
      'touchend',
      'click',
      'contextmenu',
    ]) {
      final event = web.Event(
        type,
        web.EventInit(bubbles: true, cancelable: true),
      );
      expect(input.dispatchEvent(event), isTrue);
      expect(event.defaultPrevented, isFalse);
    }
    expect(reads, 0);
    expect(await native.readClipboardText(), isNull);
  });

  test('同 form 配对控件有真实 bounds、opacity 1、可访问且 autocomplete 正确', () {
    final identifier = control('identifier');
    final password = control('password');
    expect(identifier.form, password.form);
    expect(identifier.autocomplete, 'username');
    expect(password.autocomplete, 'current-password');
    expect(password.type, 'password');
    expect(password.getAttribute('enterkeyhint'), 'done');
    for (final input in [identifier, password]) {
      expect(input.hasAttribute('aria-hidden'), isFalse);
      expect(input.getBoundingClientRect().width, greaterThan(200));
      expect(input.getBoundingClientRect().height, 24);
      expect(web.window.getComputedStyle(input).opacity, '1');
      expect(web.window.getComputedStyle(input).display, isNot('none'));
    }
  });

  test('先聚焦密码也保持 username 在 password 之前，眼睛切换保留文本/选区', () {
    overlay.dispose();
    editor.focus();
    overlay = native.createClipboardOverlay(() => reads++, () => dismissals++);
    overlay.configureAutofill('password', fields);
    overlay.update(const Rect.fromLTWH(40, 180, 1, 24), const Size(390, 844));
    final password = control('password');
    final inputs = password.form!.querySelectorAll('input');
    expect(inputs.item(0), control('identifier'));
    expect(inputs.item(1), password);
    password.value = 'studyMore';
    password.setSelectionRange(3, 3);
    password.dispatchEvent(web.Event('input'));
    overlay.configureAutofill('password', [
      fields.first,
      ClipboardAutofillField(
        key: 'password',
        hint: AutofillHints.password,
        label: '密码',
        value: passwords.last,
        bounds: fields.last.bounds,
        onChanged: passwords.add,
      ),
    ]);
    overlay.update(const Rect.fromLTWH(40, 180, 1, 24), const Size(390, 844));
    expect(control('password'), password);
    expect(password.type, 'text');
    expect(password.value, 'studyMore');
    expect(password.selectionStart, 3);
    expect(web.document.activeElement, password);
    expect(dismissals, 0);
  });

  for (final type in ['input', 'change']) {
    test('自动填充只派发 $type 也同步账号和密码，且不抢焦点', () {
      control('identifier').value = 'student@example.org';
      control('password').value = 'studyMore';
      control('password').dispatchEvent(web.Event(type));
      expect(identifiers.last.text, 'student@example.org');
      expect(passwords.last.text, 'studyMore');
      expect(web.document.activeElement, control('identifier'));
      expect(reads, 0);
    });
  }

  test('自动填充暂时聚焦配对字段不会清理 form，填入后恢复原编辑焦点', () async {
    control('identifier').value = 'student@example.org';
    control('password').value = 'studyMore';
    control('password').focus();
    control('password').dispatchEvent(web.Event('change'));
    await Future<void>.delayed(Duration.zero);
    expect(identifiers.last.text, 'student@example.org');
    expect(passwords.last.text, 'studyMore');
    expect(control('password').form!.isConnected, isTrue);
    expect(web.document.activeElement, control('identifier'));
    expect(dismissals, 0);
  });

  for (final entry in {
    AutofillHints.email: ('email', 'email'),
    AutofillHints.newPassword: ('new-password', 'text'),
    AutofillHints.oneTimeCode: ('one-time-code', 'numeric'),
  }.entries) {
    test('原生 DOM autocomplete/inputmode 映射 ${entry.key}', () {
      overlay.dispose();
      editor.focus();
      overlay = native.createClipboardOverlay(
        () => reads++,
        () => dismissals++,
      );
      overlay.configureAutofill('field', [
        ClipboardAutofillField(
          key: 'field',
          hint: entry.key,
          label: 'field',
          obscure: entry.key == AutofillHints.newPassword,
          value: const TextEditingValue(),
          bounds: const Rect.fromLTWH(40, 100, 260, 24),
          onChanged: identifiers.add,
        ),
      ]);
      overlay.update(const Rect.fromLTWH(40, 100, 1, 24), const Size(390, 844));
      expect(control('field').autocomplete, entry.value.$1);
      expect(control('field').inputMode, entry.value.$2);
    });
  }

  test('原生 paste 默认行为不取消，插入值及选区同步，不触发程序读取', () async {
    final input = control('identifier');
    final paste = web.Event('paste', web.EventInit(cancelable: true));
    input.dispatchEvent(paste);
    expect(paste.defaultPrevented, isFalse);
    input.value = 'native paste';
    input.setSelectionRange(3, 7, 'backward');
    await Future<void>.delayed(Duration.zero);
    expect(identifiers.last.text, 'native paste');
    expect(
      identifiers.last.selection,
      const TextSelection(baseOffset: 7, extentOffset: 3),
    );
    expect(reads, 0);
  });

  test('原生选区移动同步，重新布局/QuickType resize 不改选区或失焦', () {
    final input = control('identifier');
    input.value = 'abcdefgh';
    input.setSelectionRange(4, 4);
    input.dispatchEvent(web.Event('input'));
    expect(identifiers.last.selection.extentOffset, 4);
    input.setSelectionRange(1, 1);
    web.document.dispatchEvent(web.Event('selectionchange'));
    expect(identifiers.last.selection.extentOffset, 1);
    web.window.dispatchEvent(web.Event('resize'));
    expect(dismissals, 0);
    expect(web.document.activeElement, input);
    expect(input.selectionStart, 1);
  });

  test('Flutter 几何更新重新聚焦 engine editor 时原生焦点和选区恢复', () async {
    final input = control('identifier');
    input.value = 'abcdefgh';
    input.setSelectionRange(4, 4);
    input.dispatchEvent(web.Event('input'));
    editor.focus();
    await Future<void>.delayed(Duration.zero);
    expect(web.document.activeElement, input);
    expect(input.selectionStart, 4);
    expect(dismissals, 0);
  });

  test('长文字 caret 短暂越过编辑区时不隐藏或销毁全字段 input', () {
    final input = control('identifier');
    overlay.update(const Rect.fromLTWH(2000, 100, 1, 24), const Size(390, 844));
    expect(web.document.activeElement, input);
    expect(input.style.display, 'block');
    expect(input.getBoundingClientRect().width, 260);
    expect(dismissals, 0);
  });

  test('原生回车恢复 Flutter editor，再调用 next/submit', () async {
    control('identifier').dispatchEvent(
      web.KeyboardEvent('keydown', web.KeyboardEventInit(key: 'Enter')),
    );
    expect(web.document.activeElement, editor);
    await Future<void>.delayed(Duration.zero);
    expect(web.document.activeElement, editor);
    overlay.dispose();
    overlay = native.createClipboardOverlay(() => reads++, () => dismissals++);
    overlay.configureAutofill('password', fields);
    overlay.update(const Rect.fromLTWH(40, 180, 1, 24), const Size(390, 844));
    control('password').dispatchEvent(
      web.KeyboardEvent('keydown', web.KeyboardEventInit(key: 'Enter')),
    );
    expect(submissions, 1);
  });

  test('离开页面移除整个 form，延迟 paste 和 change 不再回调', () async {
    final input = control('identifier');
    final form = input.form!;
    input.dispatchEvent(web.Event('paste'));
    web.window.dispatchEvent(web.Event('pagehide'));
    input.value = 'stale';
    input.dispatchEvent(web.Event('input'));
    input.dispatchEvent(web.Event('change'));
    await Future<void>.delayed(Duration.zero);
    expect(form.isConnected, isFalse);
    expect(identifiers, isEmpty);
    expect(dismissals, 1);
    overlay.dispose();
  });
}
