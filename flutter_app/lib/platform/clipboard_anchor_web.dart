import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

import 'clipboard_overlay.dart';

_WebClipboardOverlay? _pendingBlurOverlay;

bool get clipboardOverlayCanAttach {
  final editor = web.document.activeElement;
  if (web.document.hidden) return false;
  if (_pendingBlurOverlay != null) return true;
  return editor != null &&
      (editor.isA<web.HTMLInputElement>() ||
          editor.isA<web.HTMLTextAreaElement>()) &&
      (editor.closest('flutter-view') != null ||
          editor.hasAttribute('data-linverse-caret-paste'));
}

Future<String?> readClipboardText() async => null;

ClipboardOverlay createClipboardOverlay(
  VoidCallback onPaste,
  VoidCallback onDismiss,
) => _WebClipboardOverlay(onDismiss);

class _WebClipboardOverlay implements ClipboardOverlay {
  _WebClipboardOverlay(this.onDismiss) {
    element.setAttribute('data-linverse-caret-paste', '');
    element.tabIndex = -1;
    element.style.cssText =
        'position:fixed;display:none;opacity:1;background:transparent;border:0;'
        'padding:0;margin:0;box-shadow:none;z-index:2147483647;'
        'font:400 16px linverse-auth-native,sans-serif;'
        'color:transparent;caret-color:transparent;'
        '-webkit-text-fill-color:transparent;outline:none;'
        'appearance:none;-webkit-appearance:none;';
    nativeChange = ((web.Event event) {
      if (event.type == 'selectionchange' &&
          web.document.activeElement != element) {
        return;
      }
      _flushNative();
    }).toJS;
    nativePaste = ((web.Event event) {
      scheduleMicrotask(_flushNative);
    }).toJS;
    compositionChange = ((web.Event event) {
      composingStart = event.type == 'compositionstart'
          ? element.selectionStart
          : null;
      _flushNative();
    }).toJS;
    nativeKey = ((web.Event event) {
      if (event.isA<web.KeyboardEvent>() &&
          (event as web.KeyboardEvent).key == 'Enter' &&
          !event.isComposing &&
          composingStart == null) {
        event.preventDefault();
        _flushNative();
        final submit = fields[activeKey]?.onSubmit;
        yieldingFocus = true;
        (editor as web.HTMLElement?)?.focus(
          web.FocusOptions(preventScroll: true),
        );
        submit?.call();
      }
    }).toJS;
    preventSubmit = ((web.Event event) => event.preventDefault()).toJS;
    transferFocus = ((web.Event event) {
      if (transferringFocus ||
          _isNativeControl((event as web.FocusEvent).relatedTarget)) {
        event.stopPropagation();
      }
    }).toJS;
    nativeFocus = ((web.Event event) {
      event.stopPropagation();
      if (event.target == element) return;
      scheduleMicrotask(() {
        if (disposed || !_isNativeControl(web.document.activeElement)) return;
        _flushNative();
        _focusNative();
      });
    }).toJS;
    editorBlur = ((web.Event event) {
      if (transferringFocus ||
          _isNativeControl((event as web.FocusEvent).relatedTarget)) {
        event.stopImmediatePropagation();
      }
    }).toJS;
    focusReturned = ((web.Event event) {
      blurTimer?.cancel();
      if (_pendingBlurOverlay == this) _pendingBlurOverlay = null;
      if (event.target == editor && !transferringFocus && !yieldingFocus) {
        needsFocus = true;
        scheduleMicrotask(() {
          if (!disposed && web.document.activeElement == editor) _focusNative();
        });
      }
      if (!transferringFocus) _flushNative();
    }).toJS;
    nativeForm
      ..id = 'linverse-autofill-${_nextId++}'
      ..autocomplete = 'on';
    final style = web.HTMLStyleElement()
      ..textContent =
          '@font-face {font-family:linverse-auth-native;src:url("${Uri.parse(web.document.baseURI).resolve('assets/assets/fonts/NotoSansSC-Regular.woff2')}") format("woff2");}'
          '#${nativeForm.id} input:-webkit-autofill {'
          '-webkit-text-fill-color:transparent !important;'
          '-webkit-background-clip:text !important;'
          'background-color:transparent !important;'
          'box-shadow:0 0 0 1000px transparent inset !important;}';
    nativeForm.appendChild(style);
    nativeForm.addEventListener('submit', preventSubmit);
    nativeForm.addEventListener('focusin', nativeFocus);
    nativeForm.appendChild(element);
    dismiss = ((web.Event event) {
      if (event.type == 'blur' &&
          (transferringFocus ||
              _isNativeControl((event as web.FocusEvent).relatedTarget) ||
              (event.target == element && event.relatedTarget == editor))) {
        return;
      }
      if (event.type == 'blur' &&
          (event as web.FocusEvent).relatedTarget == null &&
          !web.document.hidden) {
        _pendingBlurOverlay = this;
        blurTimer?.cancel();
        blurTimer = Timer(const Duration(milliseconds: 100), () {
          if (_pendingBlurOverlay == this) _pendingBlurOverlay = null;
          if (disposed || _ownsFocus) return;
          dispose();
          onDismiss();
        });
        return;
      }
      dispose();
      onDismiss();
    }).toJS;
    scroll = ((web.Event event) {
      final lastCaret = caret;
      final lastSize = viewSize;
      if (lastCaret != null && lastSize != null) update(lastCaret, lastSize);
    }).toJS;
    element.addEventListener('keydown', nativeKey);
    element.addEventListener('compositionstart', compositionChange);
    element.addEventListener('compositionend', compositionChange);
    element.addEventListener('blur', dismiss);
    element.addEventListener('focus', focusReturned);
    element.addEventListener('paste', nativePaste);
    web.document.addEventListener('selectionchange', nativeChange);
    editor?.addEventListener('blur', dismiss);
    editor?.addEventListener('blur', editorBlur, true.toJS);
    editor?.addEventListener('focus', focusReturned);
    editor?.addEventListener('focusout', transferFocus);
    web.document.addEventListener('visibilitychange', dismiss);
    web.window.addEventListener('pagehide', dismiss);
    web.window.addEventListener('resize', scroll);
    web.window.visualViewport?.addEventListener('resize', scroll);
    web.window.addEventListener('scroll', scroll, true.toJS);
    web.window.visualViewport?.addEventListener('scroll', scroll);
    web.document.body?.appendChild(nativeForm);
  }

  final VoidCallback onDismiss;
  static int _nextId = 0;
  final element = web.HTMLInputElement();
  final nativeForm = web.HTMLFormElement();
  final fields = <String, ClipboardAutofillField>{};
  final controls = <String, web.HTMLInputElement>{};
  final lastNative = <String, TextEditingValue>{};
  String? activeKey;
  final editor = web.document.activeElement;
  late final JSFunction dismiss;
  late final JSFunction scroll;
  late final JSFunction nativeChange;
  late final JSFunction nativePaste;
  late final JSFunction compositionChange;
  late final JSFunction nativeKey;
  late final JSFunction preventSubmit;
  late final JSFunction transferFocus;
  late final JSFunction nativeFocus;
  late final JSFunction editorBlur;
  late final JSFunction focusReturned;
  Timer? blurTimer;
  Rect? caret;
  Size? viewSize;
  bool disposed = false;
  bool transferringFocus = false;
  bool yieldingFocus = false;
  bool needsFocus = true;
  int? composingStart;

  bool get _ownsFocus =>
      web.document.activeElement == editor ||
      _isNativeControl(web.document.activeElement);

  bool _isNativeControl(web.EventTarget? target) =>
      target == element || controls.values.any((control) => control == target);

  void _focusNative() {
    if (yieldingFocus || element.style.display == 'none') return;
    needsFocus = false;
    transferringFocus = true;
    try {
      element.focus(web.FocusOptions(preventScroll: true));
      _setSelection(element, lastNative[activeKey] ?? fields[activeKey]?.value);
    } finally {
      transferringFocus = false;
    }
  }

  TextEditingValue _value(web.HTMLInputElement control) => TextEditingValue(
    text: control.value,
    composing: control == element && composingStart != null
        ? TextRange(
            start: composingStart!.clamp(0, control.value.length),
            end: (control.selectionEnd ?? control.value.length).clamp(
              composingStart!.clamp(0, control.value.length),
              control.value.length,
            ),
          )
        : TextRange.empty,
    selection: TextSelection(
      baseOffset: control.selectionDirection == 'backward'
          ? control.selectionEnd ?? control.value.length
          : control.selectionStart ?? control.value.length,
      extentOffset: control.selectionDirection == 'backward'
          ? control.selectionStart ?? control.value.length
          : control.selectionEnd ?? control.value.length,
    ),
  );

  Set<String> _flushNative() {
    final changed = <String>{};
    if (disposed) return changed;
    for (final entry in controls.entries) {
      final value = _value(entry.value);
      final previous = lastNative[entry.key];
      if (previous == value ||
          (entry.value != element && previous?.text == value.text)) {
        continue;
      }
      lastNative[entry.key] = value;
      changed.add(entry.key);
    }
    for (final key in changed) {
      if (disposed) break;
      fields[key]?.onChanged(lastNative[key]!);
    }
    return changed;
  }

  void _setSelection(web.HTMLInputElement control, TextEditingValue? value) {
    if (value == null || !value.selection.isValid) return;
    final selection = value.selection;
    final start = selection.start.clamp(0, control.value.length);
    final end = selection.end.clamp(0, control.value.length);
    if (control.selectionStart != start || control.selectionEnd != end) {
      control.setSelectionRange(
        start,
        end,
        selection.baseOffset > selection.extentOffset ? 'backward' : 'forward',
      );
    }
  }

  @override
  void configureAutofill(
    String activeKey,
    List<ClipboardAutofillField> values,
  ) {
    if (disposed) return;
    final changed = _flushNative();
    this.activeKey = activeKey;
    final ordered = [
      ...values.where((field) => field.autocompleteFor(values) == 'username'),
      ...values.where((field) => field.autocompleteFor(values) != 'username'),
    ];
    for (final field in ordered) {
      fields[field.key] = field;
      final control = controls.putIfAbsent(field.key, () {
        final input = field.key == activeKey ? element : web.HTMLInputElement();
        input
          ..id = '${nativeForm.id}-${field.key}'
          ..name = field.key
          ..tabIndex = -1;
        if (input != element) {
          input.style.cssText =
              'position:fixed;display:none;opacity:1;'
              'pointer-events:none;font:400 16px linverse-auth-native,sans-serif;'
              'color:transparent;'
              'background:transparent;caret-color:transparent;'
              '-webkit-text-fill-color:transparent;border:0;'
              'padding:0;margin:0;outline:none;';
        }
        nativeForm.appendChild(input);
        for (final type in ['input', 'change', 'select']) {
          input.addEventListener(type, nativeChange);
        }
        return input;
      });
      final type = field.obscure ? 'password' : 'text';
      if (control.type != type) {
        control.type = type;
        if (control == element) needsFocus = true;
      }
      final autocomplete = field.autocompleteFor(values);
      if (control.autocomplete != autocomplete) {
        control.autocomplete = autocomplete;
      }
      final inputMode = field.autocomplete == 'one-time-code'
          ? 'numeric'
          : field.autocomplete == 'email'
          ? 'email'
          : 'text';
      if (control.inputMode != inputMode) control.inputMode = inputMode;
      control.setAttribute('aria-label', field.label);
      control.setAttribute('autocorrect', 'off');
      control.setAttribute('autocapitalize', 'none');
      control.setAttribute('enterkeyhint', field.isLast ? 'done' : 'next');
      control.spellcheck = false;
      if (!changed.contains(field.key)) {
        if (control == element && composingStart != null) continue;
        if (control.value != field.value.text) control.value = field.value.text;
        _setSelection(control, field.value);
        lastNative[field.key] = _value(control);
      }
    }
  }

  @override
  void update(Rect caret, Size viewSize) {
    if (disposed) return;
    this.caret = caret;
    this.viewSize = viewSize;
    final view = editor?.closest('flutter-view');
    if (view == null ||
        !caret.isFinite ||
        viewSize.isEmpty ||
        web.document.hidden ||
        (!_ownsFocus && _pendingBlurOverlay != this) ||
        !(editor.isA<web.HTMLInputElement>() ||
            editor.isA<web.HTMLTextAreaElement>())) {
      for (final control in controls.values) {
        control.style.display = 'none';
      }
      return;
    }
    final bounds = view.getBoundingClientRect();
    final scaleX = bounds.width / viewSize.width;
    final scaleY = bounds.height / viewSize.height;
    final target = fields[activeKey]?.bounds ?? caret;
    final center = Offset(
      bounds.left + target.center.dx * scaleX,
      bounds.top + target.center.dy * scaleY,
    );
    final viewport = web.window.visualViewport;
    final visible = Rect.fromLTWH(
      viewport?.offsetLeft ?? 0,
      viewport?.offsetTop ?? 0,
      viewport?.width ?? web.window.innerWidth.toDouble(),
      viewport?.height ?? web.window.innerHeight.toDouble(),
    );
    if (scaleX <= 0 || scaleY <= 0) {
      for (final control in controls.values) {
        control.style.display = 'none';
      }
      return;
    }
    for (final entry in controls.entries) {
      final rect = fields[entry.key]?.bounds;
      if (rect == null || !rect.isFinite || rect.isEmpty) {
        entry.value.style.display = 'none';
        continue;
      }
      entry.value.style
        ..display = 'block'
        ..left = '${bounds.left + rect.left * scaleX}px'
        ..top = '${bounds.top + rect.top * scaleY}px'
        ..width = '${rect.width * scaleX}px'
        ..height = '${rect.height * scaleY}px';
    }
    if (needsFocus &&
        visible.contains(center) &&
        element.style.display != 'none') {
      _focusNative();
    }
  }

  @override
  void dispose() {
    if (disposed) return;
    disposed = true;
    blurTimer?.cancel();
    if (_pendingBlurOverlay == this) _pendingBlurOverlay = null;
    element.removeEventListener('keydown', nativeKey);
    element.removeEventListener('compositionstart', compositionChange);
    element.removeEventListener('compositionend', compositionChange);
    composingStart = null;
    element.removeEventListener('blur', dismiss);
    element.removeEventListener('focus', focusReturned);
    element.removeEventListener('paste', nativePaste);
    web.document.removeEventListener('selectionchange', nativeChange);
    nativeForm.removeEventListener('submit', preventSubmit);
    nativeForm.removeEventListener('focusin', nativeFocus);
    for (final control in controls.values) {
      for (final type in ['input', 'change', 'select']) {
        control.removeEventListener(type, nativeChange);
      }
      control.value = '';
    }
    controls.clear();
    fields.clear();
    lastNative.clear();
    editor?.removeEventListener('blur', dismiss);
    editor?.removeEventListener('blur', editorBlur, true.toJS);
    editor?.removeEventListener('focus', focusReturned);
    editor?.removeEventListener('focusout', transferFocus);
    web.document.removeEventListener('visibilitychange', dismiss);
    web.window.removeEventListener('pagehide', dismiss);
    web.window.removeEventListener('resize', scroll);
    web.window.visualViewport?.removeEventListener('resize', scroll);
    web.window.removeEventListener('scroll', scroll, true.toJS);
    web.window.visualViewport?.removeEventListener('scroll', scroll);
    nativeForm.remove();
  }
}
