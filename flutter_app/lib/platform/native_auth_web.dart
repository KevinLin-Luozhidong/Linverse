import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

import 'clipboard_overlay.dart';
import 'native_auth.dart';

class PersistentAuthForm implements NativeAuthForm {
  PersistentAuthForm(String identity, this.onFocus) {
    final id = 'linverse-auth-$identity';
    form =
        (web.document.getElementById(id) as web.HTMLFormElement?) ??
        (web.HTMLFormElement()..id = id);
    form
      ..autocomplete = 'on'
      ..noValidate = true;
    if (!form.isConnected) web.document.body!.appendChild(form);
    change = ((web.Event event) {
      _flush();
    }).toJS;
    paste = ((web.Event event) => scheduleMicrotask(_flush)).toJS;
    focus = ((web.Event event) {
      final target = event.target;
      onFocus(fields.keys.where((key) => controls[key] == target).firstOrNull);
    }).toJS;
    blurListener = ((web.Event event) {
      scheduleMicrotask(() {
        if (!disposed && !form.contains(web.document.activeElement)) {
          _flush();
          onFocus(null);
        }
      });
    }).toJS;
    keydown = ((web.Event event) {
      final keyboard = event as web.KeyboardEvent;
      if (keyboard.key != 'Enter' || keyboard.isComposing) return;
      event.preventDefault();
      _flush();
      final keys = fields.keys.toList();
      final index = keys.indexWhere((key) => controls[key] == event.target);
      if (index < 0) return;
      final field = fields[keys[index]]!;
      if (!field.isLast && index + 1 < keys.length) {
        controls[keys[index + 1]]!.focus();
      } else {
        field.onSubmit?.call();
      }
    }).toJS;
    submit = ((web.Event event) => event.preventDefault()).toJS;
    outside = ((web.Event event) {
      if (!form.contains(event.target as web.Node?)) blur();
    }).toJS;
    hide = ((web.Event event) {
      if (event.type == 'pagehide' || web.document.hidden) blur();
    }).toJS;
    composing = ((web.Event event) {
      compositionTarget = event.type == 'compositionstart'
          ? event.target
          : null;
      if (compositionTarget == null) _flush();
    }).toJS;
    for (final type in ['input', 'change', 'select']) {
      form.addEventListener(type, change);
    }
    form.addEventListener('paste', paste);
    form.addEventListener('focusin', focus);
    form.addEventListener('focusout', blurListener);
    form.addEventListener('keydown', keydown);
    form.addEventListener('submit', submit);
    form.addEventListener('compositionstart', composing);
    form.addEventListener('compositionend', composing);
    web.document.addEventListener('selectionchange', change);
    web.document.addEventListener('pointerdown', outside, true.toJS);
    web.document.addEventListener('visibilitychange', hide);
    web.window.addEventListener('pagehide', hide);
  }

  final ValueChanged<String?> onFocus;
  late final web.HTMLFormElement form;
  final fields = <String, ClipboardAutofillField>{};
  final controls = <String, web.HTMLInputElement>{};
  final observed = <String, TextEditingValue>{};
  late final JSFunction change,
      paste,
      focus,
      blurListener,
      keydown,
      submit,
      outside,
      hide,
      composing;
  web.EventTarget? compositionTarget;
  bool disposed = false;
  bool flushing = false;
  int domWrites = 0;
  int selectionWrites = 0;

  void _attribute(web.Element element, String name, String value) {
    if (element.getAttribute(name) == value) return;
    element.setAttribute(name, value);
    domWrites++;
  }

  TextEditingValue _value(web.HTMLInputElement input) => TextEditingValue(
    text: input.value,
    selection: TextSelection(
      baseOffset:
          (input.selectionDirection == 'backward'
              ? input.selectionEnd
              : input.selectionStart) ??
          input.value.length,
      extentOffset:
          (input.selectionDirection == 'backward'
              ? input.selectionStart
              : input.selectionEnd) ??
          input.value.length,
    ),
  );

  Set<String> _flush() {
    if (disposed || flushing) return {};
    flushing = true;
    final changes = <String, TextEditingValue>{};
    try {
      for (final key in fields.keys) {
        final input = controls[key]!;
        if (input == compositionTarget || input.disabled) continue;
        var value = _value(input);
        if (fields[key]!.autocomplete == 'one-time-code') {
          String digits(String text) => text.replaceAll(RegExp('[^0-9]'), '');
          final text = digits(value.text);
          final filtered = text.substring(0, text.length.clamp(0, 6));
          if (filtered != value.text) {
            final offset = digits(
              value.text.substring(
                0,
                value.selection.extentOffset.clamp(0, value.text.length),
              ),
            ).length.clamp(0, filtered.length);
            input.value = filtered;
            input.setSelectionRange(offset, offset);
            domWrites++;
            selectionWrites++;
            value = _value(input);
          }
        }
        final previous = observed[key];
        if (previous?.text == value.text &&
            (web.document.activeElement != input || previous == value)) {
          continue;
        }
        observed[key] = value;
        changes[key] = value;
      }
      for (final entry in changes.entries) {
        fields[entry.key]?.onChanged(entry.value);
      }
    } finally {
      flushing = false;
    }
    return changes.keys.toSet();
  }

  @override
  void sync(
    List<ClipboardAutofillField> values, {
    required String ink,
    required String placeholder,
    required bool enabled,
  }) {
    if (disposed) return;
    final changed = _flush();
    fields
      ..clear()
      ..addEntries(values.map((field) => MapEntry(field.key, field)));
    for (final input in controls.values) {
      if (!fields.containsKey(input.name)) {
        _attribute(input, 'style', 'display:none');
        if (!input.disabled) input.disabled = true;
        if (input.value.isNotEmpty) input.value = '';
        observed.remove(input.name);
      }
    }
    for (final field in values) {
      final input = controls.putIfAbsent(field.key, () {
        final id = '${form.id}-${field.key}';
        final existing = web.document.getElementById(id);
        final input =
            existing as web.HTMLInputElement? ?? web.HTMLInputElement();
        if (existing == null) {
          final label = web.HTMLLabelElement()
            ..htmlFor = id
            ..textContent = field.label;
          label.style.cssText =
              'position:absolute;width:1px;height:1px;'
              'overflow:hidden;clip-path:inset(50%);white-space:nowrap;';
          input
            ..id = id
            ..name = field.key
            ..tabIndex = 0;
          form
            ..appendChild(label)
            ..appendChild(input);
        }
        return input;
      });
      final rect = field.bounds;
      final clip = field.clipBounds;
      final visible =
          rect != null &&
          rect.isFinite &&
          !rect.isEmpty &&
          (clip == null || rect.overlaps(clip));
      final clipped = rect == null || clip == null
          ? null
          : rect.intersect(clip);
      final clipStyle = clipped == null || !visible
          ? ''
          : 'clip-path:inset(${clipped.top - rect.top}px '
                '${rect.right - clipped.right}px ${rect.bottom - clipped.bottom}px '
                '${clipped.left - rect.left}px);';
      if (input.disabled != (!enabled || (!visible && !field.contextOnly))) {
        input.disabled = !enabled || (!visible && !field.contextOnly);
        domWrites++;
      }
      _attribute(
        input,
        'type',
        field.contextOnly
            ? 'hidden'
            : field.obscure
            ? 'password'
            : 'text',
      );
      _attribute(input, 'autocomplete', field.autocompleteFor(values));
      _attribute(
        input,
        'inputmode',
        field.autocomplete == 'one-time-code'
            ? 'numeric'
            : field.autocomplete == 'email'
            ? 'email'
            : 'text',
      );
      _attribute(input, 'placeholder', field.label);
      _attribute(input, 'aria-label', field.label);
      final label = form.querySelector('label[for="${input.id}"]');
      if (label?.textContent != field.label) label?.textContent = field.label;
      _attribute(input, 'autocorrect', 'off');
      _attribute(input, 'autocapitalize', 'none');
      _attribute(input, 'spellcheck', 'false');
      _attribute(input, 'enterkeyhint', field.isLast ? 'done' : 'next');
      _attribute(
        input,
        'style',
        !visible
            ? 'display:none'
            : 'position:fixed;z-index:100;box-sizing:border-box;'
                  'left:${rect.left}px;top:${rect.top}px;width:${rect.width}px;'
                  'height:${rect.height}px;border:0;'
                  'padding:${field.paddingY}px ${field.paddingX}px;margin:0;'
                  'background:transparent;outline:none;border-radius:0;'
                  'font:400 16px linverse-auth-native,sans-serif;'
                  'line-height:${rect.height - 2 * field.paddingY}px;'
                  'letter-spacing:${field.letterSpacing}px;'
                  'color:$ink;caret-color:$ink;-webkit-text-fill-color:$ink;'
                  'opacity:1;appearance:none;-webkit-appearance:none;'
                  '--auth-placeholder:$placeholder;$clipStyle',
      );
      if (changed.contains(field.key)) {
        continue;
      }
      if (input != compositionTarget && input.value != field.value.text) {
        input.value = field.value.text;
        domWrites++;
      }
      final selection = field.value.selection;
      if (input != compositionTarget &&
          selection.isValid &&
          (input.selectionStart != selection.start ||
              input.selectionEnd != selection.end ||
              (selection.isCollapsed == false &&
                  input.selectionDirection !=
                      (selection.baseOffset > selection.extentOffset
                          ? 'backward'
                          : 'forward')))) {
        input.setSelectionRange(
          selection.start,
          selection.end,
          selection.baseOffset > selection.extentOffset
              ? 'backward'
              : 'forward',
        );
        selectionWrites++;
      }
      observed[field.key] = _value(input);
    }
  }

  @override
  void blur() {
    if (disposed) return;
    _flush();
    if (form.contains(web.document.activeElement)) {
      (web.document.activeElement as web.HTMLElement).blur();
    }
    onFocus(null);
    compositionTarget = null;
  }

  @override
  void dispose() {
    if (disposed) return;
    blur();
    disposed = true;
    for (final type in ['input', 'change', 'select']) {
      form.removeEventListener(type, change);
    }
    form.removeEventListener('paste', paste);
    form.removeEventListener('focusin', focus);
    form.removeEventListener('focusout', blurListener);
    form.removeEventListener('keydown', keydown);
    form.removeEventListener('submit', submit);
    form.removeEventListener('compositionstart', composing);
    form.removeEventListener('compositionend', composing);
    web.document.removeEventListener('selectionchange', change);
    web.document.removeEventListener('pointerdown', outside, true.toJS);
    web.document.removeEventListener('visibilitychange', hide);
    web.window.removeEventListener('pagehide', hide);
    for (final input in controls.values) {
      input
        ..value = ''
        ..disabled = true;
      input.style.display = 'none';
    }
    fields.clear();
    observed.clear();
  }
}
