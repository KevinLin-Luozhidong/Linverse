import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

import 'clipboard_overlay.dart';
import 'native_auth.dart';

class _NativeControl {
  _NativeControl(this.element, this.multiline);

  final web.HTMLElement element;
  final bool multiline;

  String get value => multiline
      ? (element as web.HTMLTextAreaElement).value
      : (element as web.HTMLInputElement).value;

  set value(String value) {
    if (multiline) {
      (element as web.HTMLTextAreaElement).value = value;
    } else {
      (element as web.HTMLInputElement).value = value;
    }
  }

  int? get selectionStart => multiline
      ? (element as web.HTMLTextAreaElement).selectionStart
      : (element as web.HTMLInputElement).selectionStart;

  int? get selectionEnd => multiline
      ? (element as web.HTMLTextAreaElement).selectionEnd
      : (element as web.HTMLInputElement).selectionEnd;

  String? get selectionDirection => multiline
      ? (element as web.HTMLTextAreaElement).selectionDirection
      : (element as web.HTMLInputElement).selectionDirection;

  bool get disabled => multiline
      ? (element as web.HTMLTextAreaElement).disabled
      : (element as web.HTMLInputElement).disabled;

  set disabled(bool value) {
    if (multiline) {
      (element as web.HTMLTextAreaElement).disabled = value;
    } else {
      (element as web.HTMLInputElement).disabled = value;
    }
  }

  bool get readOnly => multiline
      ? (element as web.HTMLTextAreaElement).readOnly
      : (element as web.HTMLInputElement).readOnly;

  set readOnly(bool value) {
    if (multiline) {
      (element as web.HTMLTextAreaElement).readOnly = value;
    } else {
      (element as web.HTMLInputElement).readOnly = value;
    }
  }

  void setSelectionRange(int start, int end, String direction) {
    if (multiline) {
      (element as web.HTMLTextAreaElement).setSelectionRange(
        start,
        end,
        direction,
      );
    } else {
      (element as web.HTMLInputElement).setSelectionRange(
        start,
        end,
        direction,
      );
    }
  }
}

class PersistentAuthForm implements NativeAuthForm {
  PersistentAuthForm(
    String identity,
    this.onFocus, {
    this.formAutocomplete = 'on',
    this.blurOnOutsideTap = true,
  }) {
    final id = 'linverse-auth-$identity';
    form =
        (web.document.getElementById(id) as web.HTMLFormElement?) ??
        (web.HTMLFormElement()..id = id);
    form
      ..autocomplete = formAutocomplete
      ..noValidate = true;
    if (!form.isConnected) web.document.body!.appendChild(form);
    change = ((web.Event event) {
      _flush();
    }).toJS;
    paste = ((web.Event event) => scheduleMicrotask(_flush)).toJS;
    focus = ((web.Event event) {
      final target = event.target;
      onFocus(
        fields.keys
            .where((key) => controls[key]?.element == target)
            .firstOrNull,
      );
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
      final keys = fields.keys.toList();
      final index = keys.indexWhere(
        (key) => controls[key]?.element == event.target,
      );
      if (index < 0) return;
      final field = fields[keys[index]]!;
      if (field.multiline) {
        if (!field.submitOnEnter || keyboard.shiftKey) return;
        event.preventDefault();
        _flush();
        field.onSubmit?.call();
        return;
      }
      event.preventDefault();
      _flush();
      if (!field.isLast && index + 1 < keys.length) {
        controls[keys[index + 1]]!.element.focus();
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
    if (blurOnOutsideTap) {
      web.document.addEventListener('pointerdown', outside, true.toJS);
    }
    web.document.addEventListener('visibilitychange', hide);
    web.window.addEventListener('pagehide', hide);
  }

  final ValueChanged<String?> onFocus;
  final String formAutocomplete;
  final bool blurOnOutsideTap;
  late final web.HTMLFormElement form;
  final fields = <String, ClipboardAutofillField>{};
  final controls = <String, _NativeControl>{};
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

  void _booleanAttribute(web.Element element, String name, bool value) {
    if (value) {
      _attribute(element, name, '');
    } else if (element.hasAttribute(name)) {
      element.removeAttribute(name);
      domWrites++;
    }
  }

  TextEditingValue _value(_NativeControl control) => TextEditingValue(
    text: control.value,
    selection: TextSelection(
      baseOffset:
          (control.selectionDirection == 'backward'
              ? control.selectionEnd
              : control.selectionStart) ??
          control.value.length,
      extentOffset:
          (control.selectionDirection == 'backward'
              ? control.selectionStart
              : control.selectionEnd) ??
          control.value.length,
    ),
  );

  _NativeControl _newControl(bool multiline) => _NativeControl(
    multiline ? web.HTMLTextAreaElement() : web.HTMLInputElement(),
    multiline,
  );

  _NativeControl _controlFor(ClipboardAutofillField field) {
    final id = '${form.id}-${field.key}';
    final current = controls[field.key];
    if (current != null && current.multiline == field.multiline) {
      return current;
    }

    final existing = web.document.getElementById(id);
    final expectedInput = !field.multiline;
    final element =
        existing != null &&
            existing.isA<web.HTMLInputElement>() == expectedInput &&
            existing.isA<web.HTMLTextAreaElement>() == field.multiline
        ? existing
        : null;
    final control = element == null
        ? _newControl(field.multiline)
        : _NativeControl(existing as web.HTMLElement, field.multiline);
    control.element.id = id;
    control.element.setAttribute('name', field.key);
    control.element.tabIndex = 0;

    if (current != null && current.element.parentNode != null) {
      current.element.parentNode!.replaceChild(
        control.element,
        current.element,
      );
    } else if (existing != null &&
        element == null &&
        existing.parentNode != null) {
      // 同一稳定 id 切换 input/textarea 时替换旧节点，保留 label[for] 关联。
      existing.parentNode!.replaceChild(control.element, existing);
    } else if (control.element.parentNode == null) {
      form.appendChild(control.element);
    }
    controls[field.key] = control;
    return control;
  }

  void _ensureLabel(_NativeControl control, ClipboardAutofillField field) {
    final label = form.querySelector(
      'label[for="${control.element.id}"]',
    ) as web.HTMLLabelElement?;
    if (label != null) {
      label.textContent = field.label;
      return;
    }
    final created = web.HTMLLabelElement()
      ..htmlFor = control.element.id
      ..textContent = field.label;
    created.style.cssText =
        'position:absolute;width:1px;height:1px;'
        'overflow:hidden;clip-path:inset(50%);white-space:nowrap;';
    form.insertBefore(created, control.element);
  }

  Set<String> _flush() {
    if (disposed || flushing) return {};
    flushing = true;
    final changes = <String, TextEditingValue>{};
    try {
      for (final key in fields.keys) {
        final control = controls[key]!;
        final field = fields[key]!;
        if (control.element == compositionTarget || control.disabled) continue;
        var value = _value(control);
        if (field.autocompleteFor(fields.values) == 'one-time-code' &&
            !field.multiline) {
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
            control.value = filtered;
            control.setSelectionRange(offset, offset, 'forward');
            domWrites++;
            selectionWrites++;
            value = _value(control);
          }
        }
        final previous = observed[key];
        if (previous?.text == value.text &&
            (web.document.activeElement != control.element ||
                previous == value)) {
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
    for (final control in controls.values) {
      if (!fields.containsKey(control.element.getAttribute('name'))) {
        _attribute(control.element, 'style', 'display:none');
        if (!control.disabled) control.disabled = true;
        if (control.value.isNotEmpty) control.value = '';
        observed.remove(control.element.getAttribute('name'));
      }
    }
    for (final field in values) {
      final control = _controlFor(field);
      final autocomplete = field.autocompleteFor(values);
      _ensureLabel(control, field);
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
      final disabled =
          !enabled || !field.enabled || (!visible && !field.contextOnly);
      if (control.disabled != disabled) {
        control.disabled = disabled;
        domWrites++;
      }
      if (!field.multiline) {
        _attribute(
          control.element,
          'type',
          field.nativeType ??
              (field.contextOnly
                  ? 'hidden'
                  : field.obscure
                  ? 'password'
                  : 'text'),
        );
      } else if (control.element.hasAttribute('type')) {
        control.element.removeAttribute('type');
        domWrites++;
      }
      _attribute(control.element, 'autocomplete', autocomplete);
      _attribute(
        control.element,
        'inputmode',
        field.inputMode ??
            (autocomplete == 'one-time-code'
                ? 'numeric'
                : autocomplete == 'email'
                ? 'email'
                : autocomplete == 'url'
                ? 'url'
                : 'text'),
      );
      _attribute(
        control.element,
        'enterkeyhint',
        field.enterKeyHint ?? (field.isLast ? 'done' : 'next'),
      );
      _attribute(
        control.element,
        'placeholder',
        field.placeholder ?? field.label,
      );
      _attribute(control.element, 'aria-label', field.label);
      _attribute(
        control.element,
        'autocorrect',
        field.autocorrect ? 'on' : 'off',
      );
      _attribute(control.element, 'autocapitalize', field.autocapitalize);
      _attribute(
        control.element,
        'spellcheck',
        field.spellcheck ? 'true' : 'false',
      );
      _booleanAttribute(control.element, 'readonly', field.readOnly);
      if (field.lang == null) {
        if (control.element.hasAttribute('lang')) {
          control.element.removeAttribute('lang');
          domWrites++;
        }
      } else {
        _attribute(control.element, 'lang', field.lang!);
      }
      control.readOnly = field.readOnly;
      final paddingLeft = field.effectivePaddingLeft;
      final paddingRight = field.effectivePaddingRight;
      final paddingTop = field.effectivePaddingTop;
      final paddingBottom = field.effectivePaddingBottom;
      final lineHeight =
          field.lineHeight ??
          (rect == null
              ? field.fontSize
              : (rect.height - paddingTop - paddingBottom));
      _attribute(
        control.element,
        'style',
        !visible
            ? 'display:none'
            : 'position:fixed;z-index:100;box-sizing:border-box;'
                  'left:${rect.left}px;top:${rect.top}px;width:${rect.width}px;'
                  'height:${rect.height}px;border:0;'
                  'padding:${paddingTop}px ${paddingRight}px ${paddingBottom}px '
                  '${paddingLeft}px;margin:0;'
                  'background:transparent;outline:none;border-radius:0;'
                  'font:400 ${field.fontSize}px linverse-auth-native,sans-serif;'
                  'line-height:${lineHeight}px;'
                  'letter-spacing:${field.letterSpacing}px;'
                  'text-align:${field.textAlign};'
                  'color:$ink;caret-color:$ink;-webkit-text-fill-color:$ink;'
                  'opacity:${field.opacity};appearance:none;-webkit-appearance:none;'
                  '${field.multiline ? 'resize:none;overflow-y:auto;white-space:pre-wrap;word-break:break-word;' : ''}'
                  '--auth-placeholder:$placeholder;$clipStyle',
      );
      if (changed.contains(field.key)) continue;
      if (control.element != compositionTarget &&
          control.value != field.value.text) {
        control.value = field.value.text;
        domWrites++;
      }
      final selection = field.value.selection;
      if (control.element != compositionTarget &&
          selection.isValid &&
          (control.selectionStart != selection.start ||
              control.selectionEnd != selection.end ||
              (selection.isCollapsed == false &&
                  control.selectionDirection !=
                      (selection.baseOffset > selection.extentOffset
                          ? 'backward'
                          : 'forward')))) {
        control.setSelectionRange(
          selection.start,
          selection.end,
          selection.baseOffset > selection.extentOffset
              ? 'backward'
              : 'forward',
        );
        selectionWrites++;
      }
      observed[field.key] = _value(control);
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
    if (blurOnOutsideTap) {
      web.document.removeEventListener('pointerdown', outside, true.toJS);
    }
    web.document.removeEventListener('visibilitychange', hide);
    web.window.removeEventListener('pagehide', hide);
    for (final control in controls.values) {
      control
        ..value = ''
        ..disabled = true;
      control.element.style.display = 'none';
    }
    fields.clear();
    observed.clear();
  }
}
