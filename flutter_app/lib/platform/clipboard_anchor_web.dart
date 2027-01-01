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

Future<String?> readClipboardText() => web.window.navigator.clipboard
    .readText()
    .toDart
    .then((text) => text.toDart);

ClipboardOverlay createClipboardOverlay(
  VoidCallback onPaste,
  VoidCallback onDismiss,
) => _WebClipboardOverlay(onPaste, onDismiss);

class _WebClipboardOverlay implements ClipboardOverlay {
  _WebClipboardOverlay(this.onPaste, this.onDismiss) {
    element.setAttribute('data-linverse-caret-paste', '');
    element.tabIndex = -1;
    element.style.cssText =
        'position:fixed;display:none;background:transparent;border:0;'
        'padding:0;margin:0;box-shadow:none;z-index:2147483647;'
        'font-size:16px;color:transparent;caret-color:transparent;'
        '-webkit-text-fill-color:transparent;outline:none;'
        'appearance:none;-webkit-appearance:none;';
    nativeChange = ((web.Event event) {
      _flushNative();
    }).toJS;
    compositionChange = ((web.Event event) {
      composingStart = event.type == 'compositionstart'
          ? element.selectionStart
          : null;
      _flushNative();
    }).toJS;
    nativeKey = ((web.Event event) {
      if (event.isA<web.KeyboardEvent>() &&
          (event as web.KeyboardEvent).key == 'Enter') {
        event.preventDefault();
        _flushNative();
        final submit = fields[activeKey]?.onSubmit;
        (editor as web.HTMLElement?)?.focus(
          web.FocusOptions(preventScroll: true),
        );
        submit?.call();
      }
    }).toJS;
    preventSubmit = ((web.Event event) => event.preventDefault()).toJS;
    transferFocus = ((web.Event event) {
      if (transferringFocus ||
          (event as web.FocusEvent).relatedTarget == element) {
        event.stopPropagation();
      }
    }).toJS;
    nativeFocus = ((web.Event event) => event.stopPropagation()).toJS;
    editorBlur = ((web.Event event) {
      if (transferringFocus ||
          (event as web.FocusEvent).relatedTarget == element) {
        event.stopImmediatePropagation();
      }
    }).toJS;
    focusReturned = ((web.Event event) {
      blurTimer?.cancel();
      if (_pendingBlurOverlay == this) _pendingBlurOverlay = null;
      if (!transferringFocus) _flushNative();
    }).toJS;
    nativeForm
      ..id = 'linverse-autofill-${_nextId++}'
      ..autocomplete = 'on';
    final style = web.HTMLStyleElement()
      ..textContent =
          '#${nativeForm.id} input:-webkit-autofill {'
          'opacity:0 !important;}'
          '#${nativeForm.id} input::-webkit-credentials-auto-fill-button {'
          'visibility:hidden;pointer-events:none;}';
    nativeForm.appendChild(style);
    nativeForm.addEventListener('submit', preventSubmit);
    nativeForm.addEventListener('focusin', nativeFocus);
    nativeForm.appendChild(element);
    down = ((web.Event event) {
      event.preventDefault();
      event.stopImmediatePropagation();
      final pointer = event as web.PointerEvent;
      if (pointer.isPrimary && pointer.button == 0) {
        pointerId = pointer.pointerId;
        origin = Offset(pointer.clientX.toDouble(), pointer.clientY.toDouble());
        if (web.document.activeElement != element) {
          transferringFocus = true;
          try {
            element.focus(web.FocusOptions(preventScroll: true));
            _setSelection(element, fields[activeKey]?.value);
          } finally {
            transferringFocus = false;
          }
        }
      } else {
        pointerId = null;
        origin = null;
      }
    }).toJS;
    up = ((web.Event event) {
      event.preventDefault();
      event.stopImmediatePropagation();
      final pointer = event as web.PointerEvent;
      final valid =
          pointerId == pointer.pointerId &&
          origin != null &&
          (Offset(pointer.clientX.toDouble(), pointer.clientY.toDouble()) -
                      origin!)
                  .distance <=
              10;
      pointerId = null;
      origin = null;
      if (event.isTrusted && valid && !disposed && _ownsFocus) {
        onPaste();
      }
    }).toJS;
    cancel = ((web.Event event) {
      pointerId = null;
      origin = null;
    }).toJS;
    suppress = ((web.Event event) {
      event.preventDefault();
      event.stopImmediatePropagation();
    }).toJS;
    dismiss = ((web.Event event) {
      if (event.type == 'blur' &&
          (transferringFocus ||
              (event as web.FocusEvent).relatedTarget == element)) {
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
    element.addEventListener('pointerdown', down);
    element.addEventListener('pointerup', up);
    element.addEventListener('pointercancel', cancel);
    element.addEventListener('keydown', nativeKey);
    element.addEventListener('compositionstart', compositionChange);
    element.addEventListener('compositionend', compositionChange);
    element.addEventListener('blur', dismiss);
    element.addEventListener('focus', focusReturned);
    for (final type in _suppressedEvents) {
      element.addEventListener(
        type,
        suppress,
        web.AddEventListenerOptions(passive: false),
      );
    }
    editor?.addEventListener('blur', dismiss);
    editor?.addEventListener('blur', editorBlur, true.toJS);
    editor?.addEventListener('focus', focusReturned);
    editor?.addEventListener('focusout', transferFocus);
    web.document.addEventListener('visibilitychange', dismiss);
    web.window.addEventListener('pagehide', dismiss);
    web.window.addEventListener('resize', dismiss);
    web.window.visualViewport?.addEventListener('resize', dismiss);
    web.window.addEventListener('scroll', scroll, true.toJS);
    web.window.visualViewport?.addEventListener('scroll', scroll);
    web.document.body?.appendChild(nativeForm);
  }

  static const _suppressedEvents = ['click'];
  final VoidCallback onPaste;
  final VoidCallback onDismiss;
  static int _nextId = 0;
  final element = web.HTMLInputElement();
  final nativeForm = web.HTMLFormElement();
  final fields = <String, ClipboardAutofillField>{};
  final controls = <String, web.HTMLInputElement>{};
  final lastNative = <String, TextEditingValue>{};
  String? activeKey;
  final editor = web.document.activeElement;
  late final JSFunction down;
  late final JSFunction up;
  late final JSFunction cancel;
  late final JSFunction suppress;
  late final JSFunction dismiss;
  late final JSFunction scroll;
  late final JSFunction nativeChange;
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
  int? pointerId;
  Offset? origin;
  int? composingStart;

  bool get _ownsFocus =>
      web.document.activeElement == editor ||
      web.document.activeElement == element;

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
    for (final field in values) {
      fields[field.key] = field;
      final control = controls.putIfAbsent(field.key, () {
        final input = field.key == activeKey ? element : web.HTMLInputElement();
        input
          ..id = '${nativeForm.id}-${field.key}'
          ..name = field.key
          ..tabIndex = -1;
        if (input != element) {
          input.style.cssText =
              'position:fixed;left:0;top:0;width:1px;height:1px;'
              'pointer-events:none;font-size:16px;color:transparent;'
              'background:transparent;caret-color:transparent;'
              '-webkit-text-fill-color:transparent;border:0;'
              'padding:0;margin:0;outline:none;';
          input.setAttribute('aria-hidden', 'true');
          nativeForm.appendChild(input);
        }
        for (final type in ['input', 'change', 'select']) {
          input.addEventListener(type, nativeChange);
        }
        return input;
      });
      final type = field.obscure ? 'password' : 'text';
      if (control.type != type) control.type = type;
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
      element.style.display = 'none';
      return;
    }
    final bounds = view.getBoundingClientRect();
    final scaleX = bounds.width / viewSize.width;
    final scaleY = bounds.height / viewSize.height;
    final center = Offset(
      bounds.left + caret.center.dx * scaleX,
      bounds.top + caret.center.dy * scaleY,
    );
    final viewport = web.window.visualViewport;
    final visible = Rect.fromLTWH(
      viewport?.offsetLeft ?? 0,
      viewport?.offsetTop ?? 0,
      viewport?.width ?? web.window.innerWidth.toDouble(),
      viewport?.height ?? web.window.innerHeight.toDouble(),
    );
    if (scaleX <= 0 || scaleY <= 0 || !visible.contains(center)) {
      element.style.display = 'none';
      return;
    }
    final target = clipboardOverlayBounds(caret);
    for (final entry in controls.entries) {
      if (entry.value == element) continue;
      final rect = fields[entry.key]?.bounds;
      if (rect == null || !rect.isFinite) continue;
      entry.value.style
        ..left = '${bounds.left + rect.left * scaleX}px'
        ..top = '${bounds.top + rect.top * scaleY}px'
        ..width = '${rect.width * scaleX}px'
        ..height = '${rect.height * scaleY}px';
    }
    element.style
      ..display = 'block'
      ..left = '${bounds.left + target.left * scaleX}px'
      ..top = '${bounds.top + target.top * scaleY}px'
      ..width = '${target.width * scaleX}px'
      ..height = '${target.height * scaleY}px';
  }

  @override
  void dispose() {
    if (disposed) return;
    disposed = true;
    blurTimer?.cancel();
    if (_pendingBlurOverlay == this) _pendingBlurOverlay = null;
    element.removeEventListener('pointerdown', down);
    element.removeEventListener('pointerup', up);
    element.removeEventListener('pointercancel', cancel);
    element.removeEventListener('keydown', nativeKey);
    element.removeEventListener('compositionstart', compositionChange);
    element.removeEventListener('compositionend', compositionChange);
    composingStart = null;
    element.removeEventListener('blur', dismiss);
    element.removeEventListener('focus', focusReturned);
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
    for (final type in _suppressedEvents) {
      element.removeEventListener(type, suppress);
    }
    editor?.removeEventListener('blur', dismiss);
    editor?.removeEventListener('blur', editorBlur, true.toJS);
    editor?.removeEventListener('focus', focusReturned);
    editor?.removeEventListener('focusout', transferFocus);
    web.document.removeEventListener('visibilitychange', dismiss);
    web.window.removeEventListener('pagehide', dismiss);
    web.window.removeEventListener('resize', dismiss);
    web.window.visualViewport?.removeEventListener('resize', dismiss);
    web.window.removeEventListener('scroll', scroll, true.toJS);
    web.window.visualViewport?.removeEventListener('scroll', scroll);
    nativeForm.remove();
  }
}
