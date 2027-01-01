import 'package:flutter/services.dart';

String clipboardAutocomplete(String hint) => switch (hint) {
  AutofillHints.username || AutofillHints.newUsername => 'username',
  AutofillHints.email => 'email',
  AutofillHints.password => 'current-password',
  AutofillHints.newPassword => 'new-password',
  AutofillHints.oneTimeCode => 'one-time-code',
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
  String get autocomplete => clipboardAutocomplete(hint);

  String autocompleteFor(Iterable<ClipboardAutofillField> fields) {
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
