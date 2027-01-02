import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/glass.dart';
import '../theme/glass_input.dart';
import '../theme/tokens.dart';
import 'clipboard_anchor.dart';
import 'native_auth.dart';

bool get usesNativeInputs => usesNativeAuth && !hasClipboardOverlayOverride;

final _nativeInputGroups = <String, _NativeInputGroup>{};

bool nativeInputFocused(String group, String fieldKey) =>
    _nativeInputGroups[group]?.focusedKey == fieldKey;

void blurNativeInputs(String group) {
  _nativeInputGroups[group]?.form.blur();
}

class NativeTextInput extends StatefulWidget {
  const NativeTextInput({
    super.key,
    required this.group,
    required this.fieldKey,
    required this.controller,
    required this.label,
    required this.contentPadding,
    this.focusNode,
    this.hint,
    this.obscure = false,
    this.enabled = true,
    this.readOnly = false,
    this.minLines = 1,
    this.maxLines = 1,
    this.keyboardType,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
    this.onFocusChange,
    this.inputFormatters,
    this.style,
    this.hintStyle,
    this.decoration,
    this.textAlign = TextAlign.start,
    this.autocomplete = 'off',
    this.inputMode,
    this.enterKeyHint,
    this.nativeType,
    this.lang,
    this.autocapitalize = 'none',
    this.autocorrect = true,
    this.spellcheck = true,
    this.glassBorderRadius,
    this.opacity = 1,
    this.submitOnEnter = false,
    this.keepFocus = false,
    this.autofocus = false,
  });

  final String group;
  final String fieldKey;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final String label;
  final String? hint;
  final bool obscure;
  final bool enabled;
  final bool readOnly;
  final int? minLines;
  final int? maxLines;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<bool>? onFocusChange;
  final List<TextInputFormatter>? inputFormatters;
  final TextStyle? style;
  final TextStyle? hintStyle;
  final InputDecoration? decoration;
  final EdgeInsets contentPadding;
  final TextAlign textAlign;
  final String autocomplete;
  final String? inputMode;
  final String? enterKeyHint;
  final String? nativeType;
  final String? lang;
  final String autocapitalize;
  final bool autocorrect;
  final bool spellcheck;
  final BorderRadius? glassBorderRadius;
  final double opacity;
  final bool submitOnEnter;
  final bool keepFocus;
  final bool autofocus;

  @override
  State<NativeTextInput> createState() => _NativeTextInputState();
}

class _NativeInputGroup with WidgetsBindingObserver {
  _NativeInputGroup(this.identity, _NativeTextInputState first) {
    WidgetsBinding.instance.addObserver(this);
    form = NativeAuthForm(
      identity,
      _onFocus,
      formAutocomplete: 'off',
      blurOnOutsideTap: !first.widget.keepFocus,
    );
    register(first);
  }

  final String identity;
  late final NativeAuthForm form;
  final members = <_NativeTextInputState>[];
  String? focusedKey;
  bool appResumed = true;
  bool disposed = false;
  bool _postFramePending = false;

  void register(_NativeTextInputState state) {
    if (!members.contains(state)) members.add(state);
    _scheduleSync();
  }

  void unregister(_NativeTextInputState state) {
    members.remove(state);
    if (focusedKey == state.widget.fieldKey) _onFocus(null);
    if (members.isEmpty) {
      disposed = true;
      WidgetsBinding.instance.removeObserver(this);
      form.dispose();
      _nativeInputGroups.remove(identity);
    } else {
      _scheduleSync();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    appResumed = state == AppLifecycleState.resumed;
    _scheduleSync();
  }

  void _onFocus(String? key) {
    if (disposed || focusedKey == key) return;
    final previous = focusedKey;
    focusedKey = key;
    for (final state in members) {
      final focused = state.widget.fieldKey == key;
      final wasFocused = state.widget.fieldKey == previous;
      if (focused || wasFocused) state._nativeFocusChanged(focused);
    }
    if (key != null) {
      final state = members
          .where((member) => member.widget.fieldKey == key)
          .firstOrNull;
      state?._scheduleEnsureVisible();
    }
  }

  void _scheduleSync() {
    if (disposed || _postFramePending) return;
    _postFramePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFramePending = false;
      if (disposed) return;
      _sync();
      _scheduleSync();
    });
  }

  void _sync() {
    if (!appResumed) {
      _syncEmpty();
      return;
    }
    final visible = [
      for (final state in members)
        if (state.mounted && state._isVisible) state,
    ];
    if (visible.isEmpty) {
      _syncEmpty();
      return;
    }
    final focusedState = visible
        .where((state) => state.widget.fieldKey == focusedKey)
        .firstOrNull;
    if (focusedKey != null &&
        (focusedState == null || !focusedState.widget.enabled)) {
      // 离屏字段不能继续占着原生焦点，否则浮层会留在当前页面上方。
      form.blur();
    }
    final palette = Tokens.palette(visible.first.context);
    form.sync(
      [
        for (final (index, state) in visible.indexed)
          state._nativeField(
            isLast:
                index == visible.length - 1 ||
                state.widget.onSubmitted != null ||
                state.widget.submitOnEnter,
          ),
      ],
      ink: _css(palette.ink),
      placeholder: _css(palette.ink3),
      enabled: true,
    );
  }

  void _syncEmpty() {
    if (focusedKey != null) form.blur();
    final state = members.where((member) => member.mounted).firstOrNull;
    if (state == null) return;
    final palette = Tokens.palette(state.context);
    form.sync(
      const [],
      ink: _css(palette.ink),
      placeholder: _css(palette.ink3),
      enabled: true,
    );
  }

  static String _css(Color color) =>
      '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0')}';
}

class _NativeTextInputState extends State<NativeTextInput> {
  late FocusNode _focusNode;
  bool _ownsFocusNode = false;
  bool _lastFlutterFocus = false;
  bool _lastNativeFocus = false;
  _NativeInputGroup? _group;
  Timer? _ensureTimer;

  bool get _isMultiline => widget.maxLines == null || widget.maxLines! > 1;

  @override
  void initState() {
    super.initState();
    _setFocusNode(widget.focusNode);
    widget.controller.addListener(_controllerChanged);
    if (usesNativeInputs) _registerNative();
  }

  void _setFocusNode(FocusNode? focusNode) {
    _focusNode = focusNode ?? FocusNode();
    _ownsFocusNode = focusNode == null;
    _focusNode.addListener(_focusChanged);
  }

  void _focusChanged() {
    final focused = _focusNode.hasFocus;
    if (_lastFlutterFocus == focused) return;
    _lastFlutterFocus = focused;
    widget.onFocusChange?.call(focused);
  }

  void _controllerChanged() {
    _group?._scheduleSync();
  }

  void _registerNative() {
    final existing = _nativeInputGroups[widget.group];
    if (existing == null) {
      final group = _NativeInputGroup(widget.group, this);
      _nativeInputGroups[widget.group] = group;
      _group = group;
    } else {
      _group = existing;
      existing.register(this);
    }
  }

  void _unregisterNative() {
    _group?.unregister(this);
    _group = null;
  }

  @override
  void didUpdateWidget(covariant NativeTextInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_controllerChanged);
      widget.controller.addListener(_controllerChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      _focusNode.removeListener(_focusChanged);
      if (_ownsFocusNode) _focusNode.dispose();
      _setFocusNode(widget.focusNode);
    }
    if (oldWidget.group != widget.group ||
        oldWidget.fieldKey != widget.fieldKey ||
        oldWidget.keepFocus != widget.keepFocus) {
      if (usesNativeInputs) {
        _unregisterNative();
        _registerNative();
      }
    }
    _group?._scheduleSync();
  }

  @override
  void dispose() {
    _ensureTimer?.cancel();
    widget.controller.removeListener(_controllerChanged);
    _unregisterNative();
    _focusNode.removeListener(_focusChanged);
    if (_ownsFocusNode) _focusNode.dispose();
    super.dispose();
  }

  bool get _isVisible {
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return false;
    var visible = true;
    context.visitAncestorElements((element) {
      if (element.widget case Offstage(:final offstage) when offstage) {
        visible = false;
        return false;
      }
      return true;
    });
    return visible && _editable?.renderEditable.attached == true;
  }

  EditableTextState? get _editable =>
      _focusNode.context?.findAncestorStateOfType<EditableTextState>();

  Rect? get _renderRect {
    final render = _editable?.renderEditable;
    if (render == null || !render.attached || !render.hasSize) return null;
    final rect = MatrixUtils.transformRect(
      render.getTransformTo(null),
      Offset.zero & render.size,
    );
    return Rect.fromLTRB(
      rect.left - widget.contentPadding.left,
      rect.top - widget.contentPadding.top,
      rect.right + widget.contentPadding.right,
      rect.bottom + widget.contentPadding.bottom,
    );
  }

  Rect? get _clipRect {
    final size = MediaQuery.sizeOf(context);
    final screen = Offset.zero & size;
    final focusContext = _focusNode.context;
    if (focusContext == null) return screen;
    final viewport =
        Scrollable.maybeOf(
              focusContext,
              axis: Axis.vertical,
            )?.context.findRenderObject()
            as RenderBox?;
    if (viewport == null || !viewport.attached || !viewport.hasSize) {
      return screen;
    }
    return (viewport.localToGlobal(Offset.zero) & viewport.size).intersect(
      screen,
    );
  }

  ClipboardAutofillField _nativeField({required bool isLast}) {
    final textStyle = widget.style ?? const TextStyle(fontSize: 16);
    final scaler = MediaQuery.textScalerOf(context);
    final fontSize = scaler.scale(textStyle.fontSize ?? 16);
    final lineHeight = textStyle.height == null
        ? null
        : scaler.scale(textStyle.fontSize ?? 16) * textStyle.height!;
    return ClipboardAutofillField(
      key: widget.fieldKey,
      hint: widget.autocomplete,
      label: widget.label,
      placeholder: widget.hint,
      value: widget.controller.value,
      obscure: widget.obscure,
      bounds: _renderRect,
      clipBounds: _clipRect,
      isLast: isLast,
      multiline: _isMultiline,
      autocompleteOverride: widget.autocomplete,
      inputMode: widget.inputMode ?? _inputMode,
      enterKeyHint: widget.enterKeyHint ?? _enterKeyHint(isLast),
      nativeType: widget.nativeType ?? _nativeType,
      lang: widget.lang,
      paddingLeft: widget.contentPadding.left,
      paddingRight: widget.contentPadding.right,
      paddingTop: widget.contentPadding.top,
      paddingBottom: widget.contentPadding.bottom,
      textAlign: _cssTextAlign,
      fontSize: fontSize,
      lineHeight: lineHeight,
      letterSpacing: textStyle.letterSpacing ?? 0,
      opacity: widget.opacity,
      autocapitalize: widget.autocapitalize,
      autocorrect: widget.autocorrect,
      spellcheck: widget.spellcheck,
      readOnly: widget.readOnly,
      enabled: widget.enabled,
      submitOnEnter: widget.submitOnEnter,
      onChanged: (value) => _group?._nativeChanged(this, value),
      onSubmit: () => _group?._nativeSubmitted(this, isLast: isLast),
    );
  }

  String get _inputMode {
    switch (widget.keyboardType?.index) {
      case 2:
        return 'numeric';
      case 5:
        return 'email';
      case 6:
        return 'url';
      default:
        return 'text';
    }
  }

  String get _nativeType {
    if (widget.obscure) return 'password';
    switch (widget.keyboardType?.index) {
      case 5:
        return 'email';
      case 6:
        return 'url';
      default:
        return 'text';
    }
  }

  String _enterKeyHint(bool isLast) {
    switch (widget.textInputAction) {
      case TextInputAction.search:
        return 'search';
      case TextInputAction.send:
        return 'send';
      case TextInputAction.done:
        return 'done';
      case TextInputAction.next:
        return 'next';
      case TextInputAction.newline:
        return 'enter';
      default:
        return isLast ? 'done' : 'next';
    }
  }

  String get _cssTextAlign => switch (widget.textAlign) {
    TextAlign.center => 'center',
    TextAlign.end => 'right',
    TextAlign.justify => 'justify',
    TextAlign.right => 'right',
    _ => 'left',
  };

  void _nativeChanged(TextEditingValue value) {
    final oldValue = widget.controller.value;
    var next = value;
    for (final formatter in widget.inputFormatters ?? const []) {
      next = formatter.formatEditUpdate(oldValue, next);
    }
    if (widget.controller.value != next) widget.controller.value = next;
    if (oldValue.text != next.text) widget.onChanged?.call(next.text);
    _group?._scheduleSync();
  }

  void _nativeSubmitted({required bool isLast}) {
    if (widget.onSubmitted != null) {
      widget.onSubmitted!(widget.controller.text);
    } else if (isLast) {
      _group?.form.blur();
    }
  }

  void _nativeFocusChanged(bool focused) {
    if (_lastNativeFocus == focused) return;
    _lastNativeFocus = focused;
    if (mounted) setState(() {});
    widget.onFocusChange?.call(focused);
    if (focused) _scheduleEnsureVisible();
  }

  void _scheduleEnsureVisible() {
    _ensureTimer?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && nativeInputFocused(widget.group, widget.fieldKey)) {
        _ensureVisibleIfCovered();
      }
    });
    _ensureTimer = Timer(const Duration(milliseconds: 350), () {
      if (mounted && nativeInputFocused(widget.group, widget.fieldKey)) {
        _ensureVisibleIfCovered();
      }
    });
  }

  void _ensureVisibleIfCovered() {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final rect = _renderRect;
    if (keyboard <= 0 || rect == null) return;
    final bottom = MediaQuery.sizeOf(context).height - keyboard;
    if (rect.bottom <= bottom) return;
    final focusContext = _focusNode.context;
    if (focusContext == null) return;
    Scrollable.ensureVisible(
      focusContext,
      alignment: .15,
      duration: const Duration(milliseconds: 250),
    );
  }

  InputDecoration get _decoration {
    final decoration = widget.decoration;
    if (decoration == null) {
      return InputDecoration(
        hintText: widget.hint,
        hintStyle: widget.hintStyle,
        contentPadding: widget.contentPadding,
      );
    }
    return decoration.copyWith(contentPadding: widget.contentPadding);
  }

  Widget _textField(BuildContext context, {required bool native}) {
    final decoration = native ? _nativeDecoration : _decoration;
    final textStyle = widget.style ?? const TextStyle(fontSize: 16);
    return TextField(
      controller: widget.controller,
      focusNode: _focusNode,
      obscureText: widget.obscure,
      enabled: widget.enabled,
      readOnly: native || widget.readOnly,
      minLines: widget.minLines,
      maxLines: widget.maxLines,
      keyboardType: widget.keyboardType,
      textInputAction: widget.textInputAction,
      inputFormatters: widget.inputFormatters,
      style: native ? textStyle.copyWith(color: Colors.transparent) : textStyle,
      decoration: decoration,
      textAlign: widget.textAlign,
      onChanged: native ? null : widget.onChanged,
      onSubmitted: native ? null : widget.onSubmitted,
      autofocus: native ? false : widget.autofocus,
      canRequestFocus: !native,
      enableInteractiveSelection: !native,
      showCursor: native ? false : null,
      autofillHints: null,
    );
  }

  InputDecoration get _nativeDecoration {
    final decoration = _decoration;
    return InputDecoration(
      icon: decoration.icon,
      iconColor: decoration.iconColor,
      label: decoration.label,
      labelText: decoration.labelText,
      labelStyle: decoration.labelStyle,
      floatingLabelStyle: decoration.floatingLabelStyle,
      helper: decoration.helper,
      helperText: decoration.helperText,
      helperStyle: decoration.helperStyle,
      helperMaxLines: decoration.helperMaxLines,
      hintText: null,
      hint: null,
      hintStyle: decoration.hintStyle,
      hintTextDirection: decoration.hintTextDirection,
      hintMaxLines: decoration.hintMaxLines,
      hintFadeDuration: decoration.hintFadeDuration,
      maintainHintHeight: decoration.maintainHintHeight,
      maintainHintSize: decoration.maintainHintSize,
      maintainLabelSize: decoration.maintainLabelSize,
      error: decoration.error,
      errorText: decoration.errorText,
      errorStyle: decoration.errorStyle,
      errorMaxLines: decoration.errorMaxLines,
      floatingLabelBehavior: decoration.floatingLabelBehavior,
      floatingLabelAlignment: decoration.floatingLabelAlignment,
      isCollapsed: decoration.isCollapsed,
      isDense: decoration.isDense,
      contentPadding: widget.contentPadding,
      prefixIcon: decoration.prefixIcon,
      prefixIconConstraints: decoration.prefixIconConstraints,
      prefix: decoration.prefix,
      prefixText: decoration.prefixText,
      prefixStyle: decoration.prefixStyle,
      prefixIconColor: decoration.prefixIconColor,
      suffixIcon: decoration.suffixIcon,
      suffixIconConstraints: decoration.suffixIconConstraints,
      suffix: decoration.suffix,
      suffixText: decoration.suffixText,
      suffixStyle: decoration.suffixStyle,
      suffixIconColor: decoration.suffixIconColor,
      counterText: decoration.counterText,
      counter: decoration.counter,
      counterStyle: decoration.counterStyle,
      filled: decoration.filled,
      fillColor: decoration.fillColor,
      focusColor: decoration.focusColor,
      hoverColor: decoration.hoverColor,
      errorBorder: decoration.errorBorder,
      focusedBorder: decoration.focusedBorder,
      focusedErrorBorder: decoration.focusedErrorBorder,
      disabledBorder: decoration.disabledBorder,
      enabledBorder: decoration.enabledBorder,
      border: decoration.border,
      enabled: decoration.enabled,
      semanticCounterText: decoration.semanticCounterText,
      alignLabelWithHint: decoration.alignLabelWithHint,
      constraints: decoration.constraints,
      visualDensity: decoration.visualDensity,
    );
  }

  Widget _withGlass(BuildContext context, Widget child) {
    final radius = widget.glassBorderRadius;
    if (radius == null) return child;
    if (!usesNativeInputs) {
      return GlassInput(borderRadius: radius, child: child);
    }
    return DecoratedBox(
      decoration: glassInputDecoration(
        context,
        focused: nativeInputFocused(widget.group, widget.fieldKey),
        borderRadius: radius,
      ),
      child: Stack(
        children: [
          child,
          Positioned.fill(
            child: ClipRRect(
              borderRadius: radius,
              child: const Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: double.infinity,
                  child: GlassInputInset(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      _withGlass(context, _textField(context, native: usesNativeInputs));
}

extension on _NativeInputGroup {
  void _nativeChanged(_NativeTextInputState state, TextEditingValue value) {
    state._nativeChanged(value);
  }

  void _nativeSubmitted(_NativeTextInputState state, {required bool isLast}) {
    state._nativeSubmitted(isLast: isLast);
  }
}
