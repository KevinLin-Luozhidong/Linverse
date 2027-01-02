import 'package:flutter/services.dart';

String clipboardAutocomplete(String hint) => switch (hint) {
  AutofillHints.username || AutofillHints.newUsername => 'username',
  AutofillHints.email => 'email',
  AutofillHints.password => 'current-password',
  AutofillHints.newPassword => 'new-password',
  AutofillHints.oneTimeCode => 'one-time-code',
  AutofillHints.url => 'url',
  AutofillHints.nickname => 'nickname',
  _ => 'off',
};

class ClipboardAutofillField {
  const ClipboardAutofillField({
    required this.key,
    required this.hint,
    required this.label,
    required this.value,
    required this.onChanged,
    this.obscure = false,
    this.onSubmit,
    this.bounds,
    this.isLast = false,
    this.contextOnly = false,
    this.paddingX = 0,
    this.paddingY = 0,
    this.letterSpacing = 0,
    this.clipBounds,
    this.autocompleteOverride,
    this.inputMode,
    this.enterKeyHint,
    this.nativeType,
    this.multiline = false,
    this.placeholder,
    this.lang,
    this.paddingLeft,
    this.paddingRight,
    this.paddingTop,
    this.paddingBottom,
    this.textAlign = 'left',
    this.fontSize = 16,
    this.lineHeight,
    this.opacity = 1,
    this.autocapitalize = 'none',
    this.autocorrect = false,
    this.spellcheck = false,
    this.readOnly = false,
    this.enabled = true,
    this.submitOnEnter = false,
  });

  final String key;
  final String hint;
  final String label;
  final TextEditingValue value;
  final ValueChanged<TextEditingValue> onChanged;
  final bool obscure;
  final VoidCallback? onSubmit;
  final Rect? bounds;
  final bool isLast;
  final bool contextOnly;
  final double paddingX;
  final double paddingY;
  final double letterSpacing;
  final Rect? clipBounds;
  final String? autocompleteOverride;
  final String? inputMode;
  final String? enterKeyHint;
  final String? nativeType;
  final bool multiline;
  final String? placeholder;
  final String? lang;
  final double? paddingLeft;
  final double? paddingRight;
  final double? paddingTop;
  final double? paddingBottom;
  final String textAlign;
  final double fontSize;
  final double? lineHeight;
  final double opacity;
  final String autocapitalize;
  final bool autocorrect;
  final bool spellcheck;
  final bool readOnly;
  final bool enabled;
  final bool submitOnEnter;
  String get autocomplete => clipboardAutocomplete(hint);

  double get effectivePaddingLeft => paddingLeft ?? paddingX;
  double get effectivePaddingRight => paddingRight ?? paddingX;
  double get effectivePaddingTop => paddingTop ?? paddingY;
  double get effectivePaddingBottom => paddingBottom ?? paddingY;

  String autocompleteFor(Iterable<ClipboardAutofillField> fields) {
    if (autocompleteOverride != null) return autocompleteOverride!;
    if (autocomplete != 'email') return autocomplete;
    final hasUsername = fields.any((field) => field.autocomplete == 'username');
    final hasPassword = fields.any(
      (field) => field.autocomplete.endsWith('password'),
    );
    return hasPassword && !hasUsername ? 'username' : autocomplete;
  }
}

abstract interface class ClipboardOverlay {
  void configureAutofill(String activeKey, List<ClipboardAutofillField> fields);
  void update(Rect caret, Size viewSize);
  void dispose();
}
