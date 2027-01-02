import 'package:flutter/foundation.dart';

import 'clipboard_overlay.dart';
import 'native_auth.dart';

class PersistentAuthForm implements NativeAuthForm {
  PersistentAuthForm(
    String identity,
    ValueChanged<String?> onFocus, {
    String formAutocomplete = 'on',
    bool blurOnOutsideTap = true,
  });

  @override
  void sync(
    List<ClipboardAutofillField> fields, {
    required String ink,
    required String placeholder,
    required bool enabled,
  }) {}

  @override
  void blur() {}

  @override
  void dispose() {}
}
